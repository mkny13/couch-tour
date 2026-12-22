package dev.mike.couchtour

import android.Manifest
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.compose.ui.platform.testTag
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.PlaylistAdd
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Layers
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.semantics.Role
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavController
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {

    private val notifPermission =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { }

    /** Set when launched from the media notification; consumed once the UI has navigated. */
    private val openNowPlaying = mutableStateOf(false)

    /** An archive.org / M3U link shared to us; consumed once the UI has navigated. */
    private val pendingExternal = mutableStateOf<ExternalSourceRef?>(null)

    private fun handleShare(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val ref = sharedExternalRef(text)
        if (ref != null) pendingExternal.value = ref
        else android.widget.Toast.makeText(this, "That link isn't an archive.org item or .m3u playlist", android.widget.Toast.LENGTH_LONG).show()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // launchMode is singleTask, so a second tap re-enters through here, not onCreate.
        setIntent(intent)
        if (intent.getBooleanExtra(EXTRA_OPEN_NOW_PLAYING, false)) openNowPlaying.value = true
        handleShare(intent)
        SyncApi.maybeApplyBaseUrlOverride(this, intent.getStringExtra(EXTRA_SYNC_BASE_URL))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        openNowPlaying.value = intent?.getBooleanExtra(EXTRA_OPEN_NOW_PLAYING, false) == true
        // Only a fresh launch: a rotation re-delivers the same intent and would re-open the screen.
        if (savedInstanceState == null) handleShare(intent)
        SyncApi.maybeApplyBaseUrlOverride(this, intent?.getStringExtra(EXTRA_SYNC_BASE_URL))

        if (savedInstanceState == null) {
            // An immediate catch-up on launch, on top of the periodic background job.
            // Fire-and-forget: sync() is a no-op if unpaired. lifecycleScope ties this launch
            // to the Activity lifecycle so the coroutine (and the Activity reference it
            // captures) is cancelled if the Activity is destroyed before sync completes.
            lifecycleScope.launch(Dispatchers.IO) {
                try {
                    CouchTourApp.startupGate.await()
                    AudioPrefetchWorker.enqueue(this@MainActivity)
                    SyncSession.sync(PhishInDb.get(this@MainActivity).progressDao())
                } catch (e: Exception) {
                    android.util.Log.w("Sync", "Launch sync failed; the periodic job will retry", e)
                    DiagnosticsLog.log("sync.error", DiagnosticsLog.Level.WARN, "code" to syncErrorCode(e))
                }
            }
        }

        // Without this the media notification (and therefore the lockscreen controls)
        // is silently suppressed on Android 13+.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            notifPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        }

        setContent {
            CouchTourTheme {
                Surface(modifier = Modifier.fillMaxSize().testTagsAsResourceIds()) { App(openNowPlaying = openNowPlaying, pendingExternal = pendingExternal) }
            }
        }
    }

    companion object {
        const val EXTRA_OPEN_NOW_PLAYING = "open_now_playing"
        const val EXTRA_SYNC_BASE_URL = "syncBaseUrl"
    }
}

@Composable
fun App(
    vm: PlayerViewModel = viewModel(),
    openNowPlaying: MutableState<Boolean> = remember { mutableStateOf(false) },
    pendingExternal: MutableState<ExternalSourceRef?> = remember { mutableStateOf(null) },
) {
    val nav = rememberNavController()
    OpenSharedSourceEffect(pendingExternal, nav)
    val state by vm.state.collectAsState()
    val availableUpdate by AppUpdater.availableUpdate.collectAsState()

    LaunchedEffect(Unit) {
        AppUpdater.checkOnLaunch()
    }

    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    val appContext = androidx.compose.ui.platform.LocalContext.current.applicationContext
    DisposableEffect(lifecycleOwner, vm) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            when (event) {
                androidx.lifecycle.Lifecycle.Event.ON_START -> vm.onForeground()
                androidx.lifecycle.Lifecycle.Event.ON_STOP -> {
                    if (CouchTourApp.startupGate.ready.value) {
                        AudioPrefetchWorker.enqueue(appContext)
                    }
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    availableUpdate?.let { update ->
        UpdateAvailableDialog(
            update = update,
            onDownload = { AppUpdater.downloadUpdate(update) },
            onSkipVersion = { AppUpdater.skipVersion(update.tagName) },
            onDismiss = { AppUpdater.dismissUpdate() },
        )
    }

    // Arriving from the media notification. Waits for the queue to be known — not just the
    // key, since shuffle queues have none — then opens the player once and clears the flag.
    LaunchedEffect(openNowPlaying.value, state.hasQueue) {
        if (openNowPlaying.value && state.hasQueue) {
            nav.navigate("player")
            openNowPlaying.value = false
        }
    }

    // Player events don't fire while a track simply advances, so tick the scrubber.
    LaunchedEffect(state.isPlaying) {
        while (state.isPlaying) {
            delay(500)
            vm.refresh()
        }
    }

    val currentRoute by nav.currentBackStackEntryAsState()
    val isPlayerRoute = currentRoute?.destination?.route == "player"
    Scaffold(
        bottomBar = {
            if (!isPlayerRoute) {
                Column {
                    if (state.hasQueue) {
                        MiniPlayer(state, vm, nav)
                    }
                    LedgerBottomBar(currentRoute?.destination?.route, nav)
                }
            }
        }
    ) { padding ->
        DisposableEffect(nav) {
            val listener = NavController.OnDestinationChangedListener { _, destination, _ ->
                val route = destination.route?.substringBefore('?')
                if (route != null) {
                    DiagnosticsLog.log("nav.route", "route" to route)
                }
            }
            nav.addOnDestinationChangedListener(listener)
            onDispose {
                nav.removeOnDestinationChangedListener(listener)
            }
        }
        NavHost(nav, startDestination = "home", modifier = Modifier.padding(padding)) {
            composable("home") { HomeScreen(vm, nav) }
            composable("artists") { ArtistsScreen(nav) }
            composable("search") { SearchScreen(vm, nav) }
            composable("library") { LibraryScreen(vm, nav) }
            composable("settings") { SettingsScreen(vm, nav) }
            composable("diagnostics") { DiagnosticsScreen(onBack = { nav.popBackStack() }) }
            composable("player") { NowPlayingScreen(vm, nav) }
            composable("history") { HistoryScreen(vm, nav) }
            composable("login") { LoginScreen(nav) }
            composable("artist/{backend}/{id}") { entry ->
                ArtistScreen(
                    backendId = entry.arguments?.getString("backend").orEmpty(),
                    artistId = entry.arguments?.getString("id").orEmpty(),
                    nav = nav,
                )
            }
            // A YouTube video row's destination (#234): the playback screen. The video's
            // title/thumb/artist travel as query args so the screen can build the queue
            // without another fetch; the id stays the single path argument.
            composable(
                "youtube/{videoId}?title={title}&thumb={thumb}&artist={artist}&artistId={artistId}",
                arguments = listOf(
                    navArgument("title") { type = NavType.StringType; defaultValue = "" },
                    navArgument("thumb") { type = NavType.StringType; defaultValue = "" },
                    navArgument("artist") { type = NavType.StringType; defaultValue = "" },
                    navArgument("artistId") { type = NavType.StringType; defaultValue = "" },
                ),
            ) { entry ->
                YouTubeVideoScreen(
                    videoId = entry.arguments?.getString("videoId").orEmpty(),
                    title = entry.arguments?.getString("title").orEmpty(),
                    thumbUrl = entry.arguments?.getString("thumb").orEmpty(),
                    artistName = entry.arguments?.getString("artist").orEmpty(),
                    artistId = entry.arguments?.getString("artistId").orEmpty(),
                    vm = vm,
                    nav = nav,
                )
            }
            composable(
                "artist/{backend}/{id}/{period}?label={label}",
                arguments = listOf(navArgument("label") { type = NavType.StringType; nullable = true }),
            ) { entry ->
                ArtistShowsScreen(
                    backendId = entry.arguments?.getString("backend").orEmpty(),
                    artistId = entry.arguments?.getString("id").orEmpty(),
                    periodId = entry.arguments?.getString("period").orEmpty(),
                    periodLabel = entry.arguments?.getString("label"),
                    nav = nav,
                )
            }
            composable(
                "recording/{backend}/{artistId}/{date}?src={src}&resumeIndex={resumeIndex}&resumeMs={resumeMs}",
                arguments = listOf(
                    navArgument("src") { type = NavType.StringType; nullable = true },
                    // Carried by the source picker when it catches this show mid-playback
                    // (#17) — a query param, not an Int/Long NavType, because those can't be
                    // nullable and most navigations to this route have neither.
                    navArgument("resumeIndex") { type = NavType.StringType; nullable = true },
                    navArgument("resumeMs") { type = NavType.StringType; nullable = true },
                ),
            ) { entry ->
                RecordingScreen(
                    backendId = entry.arguments?.getString("backend").orEmpty(),
                    artistId = entry.arguments?.getString("artistId").orEmpty(),
                    date = entry.arguments?.getString("date").orEmpty(),
                    recordingId = entry.arguments?.getString("src"),
                    resumeIndex = entry.arguments?.getString("resumeIndex")?.toIntOrNull(),
                    resumeMs = entry.arguments?.getString("resumeMs")?.toLongOrNull(),
                    vm = vm,
                    nav = nav,
                )
            }
            composable("shows/{period}") { entry ->
                ShowsScreen(entry.arguments?.getString("period").orEmpty(), nav)
            }
            composable("show/{date}") { entry ->
                ShowScreen(entry.arguments?.getString("date").orEmpty(), vm, nav)
            }
            composable("playlists") {
                PlaylistsScreen("Playlists", nav) { PhishInApi.playlists() }
            }
            composable("playlist/{slug}") { entry ->
                PlaylistScreen(entry.arguments?.getString("slug").orEmpty(), vm, nav)
            }
            composable("mine/playlists") {
                PlaylistsScreen("My playlists", nav) {
                    // "mine" and "liked" are separate filters; the page shows both together.
                    (PhishInApi.playlists(filter = "mine") + PhishInApi.playlists(filter = "liked"))
                        .distinctBy { it.slug }
                }
            }
            composable("mine/shows") { MyShowsScreen(nav) }
            composable("mine/tracks") { MyTracksScreen(vm, nav) }
            composable("local-playlists") { LocalPlaylistsScreen(vm, nav) }
            composable("local-playlist/{id}") { entry ->
                LocalPlaylistScreen(entry.arguments?.getString("id").orEmpty(), vm, nav)
            }
            composable(EXTERNAL_ROUTE) { entry ->
                val ref = externalRefFromRoute(entry.arguments?.getString("kind"), entry.arguments?.getString("value"))
                if (ref != null) ExternalSourceScreen(ref, vm, nav) else Loading()
            }
            composable(YOUTUBE_CHANNEL_ROUTE) { entry ->
                val locator = decodeChannelLocator(entry.arguments?.getString("locator"))
                if (locator != null) YouTubeChannelScreen(locator, vm, nav) else Loading()
            }
            composable(
                VENUE_ROUTE,
                arguments = listOf(
                    navArgument("name") { type = NavType.StringType; defaultValue = "" },
                    navArgument("location") { type = NavType.StringType; defaultValue = "" },
                    navArgument("artist") { type = NavType.StringType; defaultValue = "" },
                ),
            ) { entry ->
                VenueScreen(
                    name = entry.arguments?.getString("name").orEmpty(),
                    location = entry.arguments?.getString("location").orEmpty(),
                    artist = entry.arguments?.getString("artist").orEmpty(),
                    nav = nav,
                )
            }
            composable(TAG_ROUTE) { entry ->
                TagScreen(entry.arguments?.getString("slug").orEmpty(), nav, vm)
            }
            composable(TAGS_ROUTE) {
                TagsIndexScreen(nav)
            }
            composable("sync") { SyncScreen(vm, nav) }
            composable("scan") { ScanScreen(nav) }
        }
    }
}

// ---------------------------------------------------------------- screens

/**
 * Heart toggle for a Relisten [PlayableTrack] (#11, #372), backed by [LikedTracks]. Deliberately
 * separate from phish.in's [LikeButton]: no account gate, no server round-trip, no public
 * count — just a local like.
 */
@Composable
internal fun LikeTrackButton(
    ref: LikedTrackRef,
    modifier: Modifier = Modifier,
    iconSize: Dp = 18.dp,
) {
    val likedIds by LikedTracks.ids.collectAsState()
    val liked = ref.id in likedIds
    IconButton(onClick = { LikedTracks.toggle(ref) }, modifier = modifier) {
        Icon(
            if (liked) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
            if (liked) "Unlike" else "Like",
            tint = if (liked) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(iconSize)
        )
    }
}

@Composable
internal fun LikeTrackButton(
    trackId: String,
    modifier: Modifier = Modifier,
    iconSize: Dp = 18.dp,
) {
    LikeTrackButton(LikedTrackRef(id = trackId), modifier, iconSize)
}

/**
 * Add-to-playlist button for either backend's track row (#12) — [buildRef] is called with
 * `playlistId`/`position` left as placeholders; [PlayerViewModel.addToLocalPlaylist] fills
 * both in. A bottom sheet, matching [SourcePicker]'s reasoning: playlists here can run long
 * enough (and "New playlist" needs its own row) that a [DropdownMenu] would cramp them.
 */
@Composable
internal fun AddToPlaylistButton(
    vm: PlayerViewModel,
    modifier: Modifier = Modifier,
    iconSize: Dp = 18.dp,
    tint: Color = LocalLedgerColors.current.accentIcon,
    buildRef: () -> LocalPlaylistTrackEntity
) {
    var open by remember { mutableStateOf(false) }

    IconButton(onClick = { open = true }, modifier = modifier) {
        Icon(Icons.AutoMirrored.Filled.PlaylistAdd, "Add to playlist", modifier = Modifier.size(iconSize), tint = tint)
    }
    AddToPlaylistSheet(
        open = open,
        onDismiss = { open = false },
        vm = vm,
        buildRef = buildRef,
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AddToPlaylistSheet(
    open: Boolean,
    onDismiss: () -> Unit,
    vm: PlayerViewModel,
    buildRef: () -> LocalPlaylistTrackEntity,
) {
    var creating by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    if (open) {
        val playlists by vm.localPlaylistDao.playlists().collectAsState(initial = emptyList())
        ModalBottomSheet(onDismissRequest = onDismiss) {
            LazyColumn {
                item {
                    RowItem("New playlist", "", null) {
                        onDismiss()
                        creating = true
                    }
                }
                items(playlists, key = { it.id }) { playlist ->
                    RowItem(
                        title = playlist.name,
                        subtitle = "${playlist.trackCount} ${plural(playlist.trackCount, "track")}",
                        artUrl = null,
                    ) {
                        onDismiss()
                        vm.addToLocalPlaylist(playlist.id, buildRef())
                    }
                }
            }
        }
    }
    if (creating) {
        NewPlaylistDialog(
            onDismiss = { creating = false },
            onCreate = { name ->
                creating = false
                scope.launch {
                    val id = vm.createLocalPlaylist(name)
                    vm.addToLocalPlaylist(id, buildRef())
                }
            },
        )
    }
}

/**
 * Long-press context menu for track rows: Favorite/Unfavorite (via [likedTrackRef] for
 * Relisten/External tracks or [likeState] when signed in for Phish.in tracks) and Add to
 * playlist (when [vm] and [buildPlaylistRef] are provided).
 */
@Composable
internal fun TrackContextMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    vm: PlayerViewModel? = null,
    likeState: LikeState? = null,
    likedTrackRef: LikedTrackRef? = null,
    buildPlaylistRef: (() -> LocalPlaylistTrackEntity)? = null,
) {
    val signedIn by Session.username.collectAsState()
    val likedIds by LikedTracks.ids.collectAsState()
    var addToPlaylistOpen by remember { mutableStateOf(false) }

    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        if (likedTrackRef != null) {
            val liked = likedTrackRef.id in likedIds
            DropdownMenuItem(
                text = { Text(if (liked) "Unfavorite" else "Favorite") },
                leadingIcon = {
                    Icon(
                        if (liked) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                        contentDescription = null,
                    )
                },
                onClick = {
                    onDismiss()
                    LikedTracks.toggle(likedTrackRef)
                },
            )
        } else if (likeState != null && signedIn != null) {
            DropdownMenuItem(
                text = { Text(if (likeState.liked) "Unfavorite" else "Favorite") },
                leadingIcon = {
                    Icon(
                        if (likeState.liked) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                        contentDescription = null,
                    )
                },
                enabled = !likeState.busy,
                onClick = {
                    onDismiss()
                    likeState.toggle()
                },
            )
        }
        if (vm != null && buildPlaylistRef != null) {
            DropdownMenuItem(
                text = { Text("Add to playlist") },
                leadingIcon = {
                    Icon(Icons.AutoMirrored.Filled.PlaylistAdd, contentDescription = null)
                },
                onClick = {
                    onDismiss()
                    addToPlaylistOpen = true
                },
            )
        }
    }

    if (vm != null && buildPlaylistRef != null) {
        AddToPlaylistSheet(
            open = addToPlaylistOpen,
            onDismiss = { addToPlaylistOpen = false },
            vm = vm,
            buildRef = buildPlaylistRef,
        )
    }
}

@Composable
internal fun NewPlaylistDialog(onDismiss: () -> Unit, onCreate: (String) -> Unit) {
    var name by rememberSaveable { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("New playlist") },
        text = {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it },
                label = { Text("Name") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
        },
        confirmButton = {
            TextButton(enabled = name.isNotBlank(), onClick = { onCreate(name.trim()) }) { Text("Create") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
internal fun ThemePickerDialog(
    currentMode: ThemeMode,
    onDismiss: () -> Unit,
    onSelect: (ThemeMode) -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Choose theme") },
        text = {
            Column {
                listOf(
                    ThemeMode.AUTO to "Auto (system default)",
                    ThemeMode.LIGHT to "Light",
                    ThemeMode.DARK to "Dark",
                ).forEach { (mode, label) ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .selectable(
                                selected = (mode == currentMode),
                                onClick = { onSelect(mode) },
                                role = Role.RadioButton,
                            )
                            .padding(vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(
                            selected = (mode == currentMode),
                            onClick = null,
                        )
                        Spacer(Modifier.width(12.dp))
                        Text(text = label, style = MaterialTheme.typography.bodyLarge)
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        },
    )
}

@Composable
internal fun SearchResultsList(
    results: SearchHits?,
    vm: PlayerViewModel,
    nav: NavHostController,
) {
    if (results == null) {
        Loading()
        return
    }
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var selectedTag by rememberSaveable { mutableStateOf<String?>("All") }
    var sortMode by rememberSaveable { mutableStateOf(SearchSortMode.RELEVANCE) }
    var sortMenuOpen by remember { mutableStateOf(false) }
    val artistsPresent = results.artistsPresent
    // Selection survives to a different query only by accident of key reuse — clear it once
    // the artist it named is no longer among the hits.
    val selectedArtist = artistsPresent.firstOrNull { "${it.backend.id}/${it.id}" == selected }
    val rArtist = results.filteredTo(selectedArtist)

    val availableTags = remember(rArtist) {
        val showTags = rArtist.shows.flatMap { it.tags }.map { it.name }
        val trackTags = rArtist.tracks.flatMap { it.tags }.map { it.name }
        val all = (showTags + trackTags).distinctBy { it.lowercase() }
        if (all.isNotEmpty()) listOf("All") + all else emptyList()
    }

    // A tag picked for an earlier query (or another artist chip) that these hits don't carry
    // falls back to All (uat-004) — filtering by it would only ever say "Nothing matched."
    val activeTag = selectedTag?.takeIf { tag ->
        !tag.equals("All", ignoreCase = true) && availableTags.any { it.equals(tag, ignoreCase = true) }
    }
    LaunchedEffect(activeTag) { if (activeTag == null) selectedTag = null }

    val r = remember(rArtist, activeTag) {
        if (activeTag == null) {
            rArtist
        } else {
            val tag = activeTag
            rArtist.copy(
                shows = rArtist.shows.filterByTag(tag),
                tracks = rArtist.tracks.filter { it.tags.any { t -> t.name.equals(tag, ignoreCase = true) } },
                artists = emptyList(),
                slices = emptyList(),
                playlists = emptyList(),
            )
        }
    }

    Column(Modifier.fillMaxSize()) {
        if (artistsPresent.size > 1) {
            LazyRow(
                contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                item {
                    FilterChip(
                        selected = selected == null,
                        onClick = { selected = null },
                        label = { Text("All") },
                    )
                }
                items(artistsPresent, key = { "${it.backend.id}/${it.id}" }) { artist ->
                    val key = "${artist.backend.id}/${artist.id}"
                    FilterChip(
                        selected = selected == key,
                        onClick = { selected = if (selected == key) null else key },
                        label = { Text(artist.name) },
                    )
                }
            }
            Spacer(Modifier.height(4.dp))
        }

        if (availableTags.size > 1) {
            LazyRow(
                contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(availableTags, key = { it }) { tag ->
                    val isSelected = (activeTag == null && tag == "All") ||
                        activeTag.equals(tag, ignoreCase = true)
                    FilterChip(
                        selected = isSelected,
                        onClick = { selectedTag = if (tag == "All") null else tag },
                        label = { Text(tag) },
                    )
                }
            }
            Spacer(Modifier.height(4.dp))
        }

        // A third stacked chip row here would be too much chrome on top of the artist and
        // tag rows above, so this is one compact line rather than a LazyRow of its own (#91).
        if (r.shows.isNotEmpty() || r.tracks.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.End,
            ) {
                Box {
                    TextButton(onClick = { sortMenuOpen = true }) {
                        Text("Sort: ${sortMode.label}")
                        Icon(Icons.Default.KeyboardArrowDown, null)
                    }
                    DropdownMenu(expanded = sortMenuOpen, onDismissRequest = { sortMenuOpen = false }) {
                        SearchSortMode.entries.forEach { mode ->
                            DropdownMenuItem(
                                text = { Text(mode.label) },
                                onClick = { sortMode = mode; sortMenuOpen = false },
                            )
                        }
                    }
                }
            }
        }

        if (r.isEmpty) {
            val message = if (results.failed.isNotEmpty()) {
                "Couldn't search " + results.failed.joinToString(" or ") { backend ->
                    when (backend) {
                        Backend.PHISHIN -> "Phish"
                        Backend.RELISTEN -> "Relisten"
                        Backend.YOUTUBE -> "YouTube"
                    }
                } + "."
            } else {
                "Nothing matched."
            }
            Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
            return
        }

        LazyColumn(Modifier.testTag(A11yTags.SEARCH_RESULTS)) {
            if (r.artists.isNotEmpty()) {
                item {
                    Column(Modifier.testTag(A11yTags.SEARCH_SECTION_ARTISTS)) {
                        SectionHeader("Artists")
                        r.artists.forEach { artist ->
                            RowItem(
                                title = artist.name,
                                subtitle = if (artist.showCount > 0) "${artist.showCount} ${plural(artist.showCount, "show")}" else null,
                                artUrl = null,
                                onClick = { nav.navigate("artist/${artist.backend.id}/${artist.id}") }
                            )
                        }
                    }
                }
            }
            if (r.shows.isNotEmpty()) {
                item {
                    Column(Modifier.testTag(A11yTags.SEARCH_SECTION_SHOWS)) {
                        SectionHeader("Shows")
                        r.shows.sortedByMode(sortMode).forEach { show ->
                    RowItem(
                        title = show.date,
                        subtitle = listOfNotNull(
                            if (show.artist.backend != Backend.PHISHIN) show.artist.name else null,
                            show.where.ifBlank { null },
                        ).joinToString(" · "),
                        artUrl = show.artUrl,
                        tags = show.tags,
                        onTagClick = { tag -> selectedTag = tag },
                        show = show,
                        onClick = {
                            when (show.artist.backend) {
                                Backend.PHISHIN -> nav.navigate("show/${show.date}")
                                Backend.RELISTEN -> nav.navigate("recording/relisten/${show.artist.id}/${show.date}")
                                // Search hits are tape shows; YouTube has no term search.
                                Backend.YOUTUBE -> Unit
                            }
                        }
                    )
                }
                    }
                }
            }
            SliceKind.entries.forEach { kind ->
                val slices = r.slices.filter { it.kind == kind }
                if (slices.isNotEmpty()) {
                    item { SectionHeader(kind.heading) }
                    items(slices, key = { "${kind.name}-${it.artist.backend.id}-${it.artist.id}-${it.period.id}" }) { slice ->
                        RowItem(
                            title = slice.period.label,
                            subtitle = if (slice.period.showCount > 0) {
                                "${slice.artist.name} · ${slice.period.showCount} ${plural(slice.period.showCount, "show")}"
                            } else {
                                slice.artist.name
                            },
                            artUrl = null,
                            onClick = {
                                val encodedPeriod = android.net.Uri.encode(slice.period.id)
                                val encodedLabel = android.net.Uri.encode(slice.period.label)
                                nav.navigate("artist/${slice.artist.backend.id}/${slice.artist.id}/$encodedPeriod?label=$encodedLabel")
                            }
                        )
                    }
                }
            }
            if (r.playlists.isNotEmpty()) {
                item { SectionHeader("Playlists") }
                items(r.playlists, key = { "pl-${it.slug}" }) { PlaylistRow(it, nav) }
            }
            if (r.tracks.isNotEmpty()) {
                item {
                    Column(Modifier.testTag(A11yTags.SEARCH_SECTION_TRACKS)) {
                        SectionHeader("Tracks")
                        r.tracks.sortedByMode(sortMode).forEach { track ->
                    val likeState = rememberLikeState(Likable.Track, track.id, track.likedByUser, track.likesCount)
                    var menuOpen by remember { mutableStateOf(false) }
                    Box {
                        RowItem(
                            title = track.title,
                            subtitle = listOfNotNull(
                                track.showDate, track.venueName, track.venueLocation
                            ).joinToString(" · "),
                            artUrl = track.showAlbumCoverUrl,
                            tags = track.tags.map { it.toTagRef() },
                            onTagClick = { tag -> selectedTag = tag },
                            trailing = fmt(track.duration),
                            trailingContent = {
                                LikeButton(
                                    Likable.Track, track.id,
                                    track.likedByUser, track.likesCount,
                                    state = likeState,
                                )
                            },
                            onLongClick = { menuOpen = true },
                            onClick = { vm.playTrack(track) }
                        )
                        TrackContextMenu(
                            expanded = menuOpen,
                            onDismiss = { menuOpen = false },
                            vm = vm,
                            likeState = likeState,
                            buildPlaylistRef = {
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
                            },
                        )
                    }
                }
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------- pieces

@Composable
internal fun ResumeBanner(progress: Progress, modifier: Modifier = Modifier, onResume: () -> Unit) {
    Row(
        modifier
            .fillMaxWidth()
            .clickable(onClick = onResume)
            .background(MaterialTheme.colorScheme.primaryContainer)
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Icons.Default.PlayArrow, null, tint = MaterialTheme.colorScheme.onPrimaryContainer)
        Spacer(Modifier.width(10.dp))
        Text(
            "Resume “${progress.trackTitle}” at ${fmt(progress.positionMs)}",
            fontSize = 14.sp,
            color = MaterialTheme.colorScheme.onPrimaryContainer,
        )
    }
}

/** Navigates to whatever a queue key points at. The optional context only matters for
 *  YouTube queues (#234), which are keyed by video id alone — the title/thumb/artist that
 *  the player route wants come from whichever progress row the caller has on hand. */
internal fun openQueueKey(
    key: String,
    nav: NavHostController,
    trackTitle: String? = null,
    artUrl: String? = null,
    artistName: String? = null,
) {
    val ref = parseQueueKey(key) ?: return
    when (ref.kind) {
        QueueKind.PLAYLIST -> nav.navigate("playlist/${ref.id}")
        QueueKind.SHOW -> nav.navigate("show/${ref.id}")
        QueueKind.RECORDING -> {
            val rec = parseRecordingId(ref.id) ?: return
            nav.navigate("recording/${Backend.RELISTEN.id}/${rec.artistSlug}/${rec.date}?src=${rec.sourceId}")
        }
        QueueKind.LOCAL_PLAYLIST -> nav.navigate("local-playlist/${ref.id}")
        QueueKind.ARCHIVE -> nav.navigate(externalRoute(ExternalSourceRef.Archive(ref.id)))
        // An m3u key is a hash; until its record syncs in there's no URL to open, so say so.
        QueueKind.M3U -> ExternalSourcesStore.m3uUrlFor(ref.key)
            ?.let { nav.navigate(externalRoute(ExternalSourceRef.M3u(it))) }
            ?: showMissingM3uRecordNotice(nav.context)
        QueueKind.YOUTUBE -> nav.navigate(
            youtubeRoute(ref.id, trackTitle, artUrl, artistName, artistId = "")
        )
        QueueKind.YOUTUBE_PLAYLIST -> nav.navigate(
            externalRoute(ExternalSourceRef.YouTube(YouTubeRef.Playlist(ref.id)))
        )
    }
}

internal fun openQueue(progress: Progress, nav: NavHostController) =
    openQueueKey(progress.queueKey, nav)

/**
 * Heart plus count. Owns its own state so a row updates immediately, and rolls back if the
 * request fails rather than showing a like that didn't happen. Signed out it still shows
 * the count, since that's public, but tapping is inert.
 */
@Stable
internal class LikeState(
    val type: Likable,
    val id: Long,
    initiallyLiked: Boolean,
    initialCount: Int,
    private val scope: CoroutineScope,
) {
    var liked by mutableStateOf(initiallyLiked)
        private set
    var count by mutableIntStateOf(initialCount)
        private set
    var busy by mutableStateOf(false)
        private set

    fun toggle() {
        if (Session.username.value == null || busy) return
        val wasLiked = liked
        liked = !wasLiked
        count += if (wasLiked) -1 else 1
        busy = true
        scope.launch {
            val result = runCatching {
                if (wasLiked) PhishInApi.unlike(type, id) else PhishInApi.like(type, id)
            }
            if (result.isFailure) {
                liked = wasLiked
                count += if (wasLiked) 1 else -1
            }
            busy = false
        }
    }
}

@Composable
internal fun rememberLikeState(
    type: Likable,
    id: Long,
    initiallyLiked: Boolean,
    initialCount: Int,
): LikeState {
    val scope = rememberCoroutineScope()
    return remember(type, id) {
        LikeState(type, id, initiallyLiked, initialCount, scope)
    }
}

@Composable
internal fun LikeButton(
    type: Likable,
    id: Long,
    initiallyLiked: Boolean,
    initialCount: Int,
    modifier: Modifier = Modifier,
    iconSize: Dp = 18.dp,
    state: LikeState = rememberLikeState(type, id, initiallyLiked, initialCount),
) {
    val signedIn by Session.username.collectAsState()

    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .clip(RoundedCornerShape(14.dp))
            .then(
                if (signedIn == null) Modifier else Modifier.clickable(enabled = !state.busy) {
                    state.toggle()
                }
            )
            .padding(horizontal = 8.dp, vertical = 8.dp)
    ) {
        Icon(
            if (state.liked) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
            if (state.liked) "Unlike" else "Like",
            tint = if (state.liked) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(iconSize)
        )
        if (state.count > 0) {
            Spacer(Modifier.width(4.dp))
            Text("${state.count}", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}


@Composable
internal fun MiniPlayer(state: PlayerState, vm: PlayerViewModel, nav: NavHostController) {
    val ledger = LocalLedgerColors.current
    Column(
        Modifier
            .fillMaxWidth()
            .background(ledger.cardSurface)
            .border(1.dp, ledger.panelBorder)
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .testTag(A11yTags.MINIPLAYER_ROW)
                .clickable { nav.navigate("player") }
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (!state.artUrl.isNullOrEmpty()) {
                ShowArtwork(
                    artUrl = state.artUrl,
                    contentDescription = "Open ${state.queueTitle}",
                    artistName = state.artistName.ifEmpty { if (state.backend == Backend.PHISHIN.id) PHISH.name else null },
                    date = state.showDate,
                    venue = state.venueName,
                    modifier = Modifier.size(40.dp).clip(RoundedCornerShape(8.dp)),
                )
            } else {
                CoverArtPlaceholder(
                    modifier = Modifier.size(40.dp),
                    cornerRadius = 8.dp
                )
            }
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    text = displayTrackTitle(state.trackTitle, state.queueKey).ifEmpty { "Not Playing" },
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Medium,
                    color = ledger.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val miniArtist = if (state.backend == Backend.RELISTEN.id && state.artistId.isNotEmpty()) {
                    ArtistRef(Backend.RELISTEN, state.artistId, state.artistName)
                } else if (state.artistName.isNotEmpty() || state.backend == Backend.PHISHIN.id) PHISH else null
                if (state.showDate.isNotEmpty() && miniArtist != null) {
                    // Date and artist link out; the rest of the row still opens the player.
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 1.dp)) {
                        EntityLink(
                            text = state.showDate,
                            onClick = { nav.openShow(miniArtist, state.showDate) },
                            color = ledger.textMuted,
                            fontSize = 12.sp,
                            tag = A11yTags.MINIPLAYER_LINK_DATE,
                            maxLines = 1,
                            minTouchHeight = 24.dp,
                        )
                        if (state.artistName.isNotEmpty()) {
                            Text(" · ", fontSize = 12.sp, color = ledger.textMuted)
                            EntityLink(
                                text = state.artistName,
                                onClick = { nav.openArtist(miniArtist) },
                                color = ledger.textMuted,
                                fontSize = 12.sp,
                                tag = A11yTags.MINIPLAYER_LINK_ARTIST,
                                maxLines = 1,
                                minTouchHeight = 24.dp,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                        }
                        Text(" · ${state.audioFormat}", fontSize = 12.sp, color = ledger.textMuted, maxLines = 1)
                    }
                } else {
                    val subtitle = when {
                        state.showDate.isNotEmpty() -> "${state.showDate} · ${state.audioFormat}"
                        // External compilations carry a per-track artist distinct from the queue title (#1081).
                        state.artistName.isNotEmpty() && state.artistName != state.queueTitle &&
                            state.artistName != state.showTitle -> "${state.artistName} · ${state.audioFormat}"
                        state.showTitle.isNotEmpty() -> "${state.showTitle} · ${state.audioFormat}"
                        else -> state.queueTitle
                    }
                    if (subtitle.isNotEmpty()) {
                        Text(
                            text = subtitle,
                            fontSize = 12.sp,
                            color = ledger.textMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(top = 1.dp)
                        )
                    }
                }
            }
            IconButton(onClick = { vm.togglePlayPause() }, modifier = Modifier.size(40.dp)) {
                if (state.isBuffering) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(20.dp),
                        strokeWidth = 2.dp,
                        color = ledger.textPrimary,
                    )
                } else {
                    Icon(
                        imageVector = if (state.isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                        contentDescription = if (state.isPlaying) "Pause" else "Play",
                        tint = ledger.textPrimary,
                        modifier = Modifier.size(22.dp)
                    )
                }
            }
            IconButton(onClick = { vm.next() }, modifier = Modifier.size(36.dp)) {
                Icon(
                    Icons.Default.SkipNext,
                    contentDescription = "Next",
                    tint = ledger.textSecondary,
                    modifier = Modifier.size(20.dp)
                )
            }
        }
        if (state.durationMs > 0) {
            val fraction = (state.positionMs.toFloat() / state.durationMs).coerceIn(0f, 1f)
            Box(
                Modifier
                    .fillMaxWidth()
                    .height(2.dp)
                    .background(ledger.textPrimary.copy(alpha = 0.12f))
            ) {
                Box(
                    Modifier
                        .fillMaxWidth(fraction)
                        .height(2.dp)
                        .background(ledger.specGradient)
                )
            }
        }
    }
}

@Composable
fun LedgerBottomBar(currentRoute: String?, nav: NavHostController) {
    val ledger = LocalLedgerColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(ledger.cardSurface)
            .border(1.dp, ledger.panelBorder)
            .navigationBarsPadding()
            .padding(vertical = 8.dp),
        horizontalArrangement = Arrangement.SpaceAround,
        verticalAlignment = Alignment.CenterVertically
    ) {
        val isHome = currentRoute == "home"
        val isSearch = currentRoute in listOf("artists", "search")
        val isLibrary = currentRoute in listOf("library", "local-playlists", "playlists", "mine/shows", "mine/tracks", "mine/playlists")
        val isHistory = currentRoute == "history"
        val isSettings = currentRoute in listOf("settings", "sync", "login", "scan")

        BottomNavItem(
            label = "Home",
            icon = Icons.Default.Home,
            selected = isHome,
            testTag = A11yTags.NAV_HOME,
            onClick = {
                if (!isHome) {
                    nav.navigate("home") {
                        popUpTo("home") { inclusive = true }
                    }
                }
            }
        )
        BottomNavItem(
            label = "Search",
            icon = Icons.Default.Search,
            selected = isSearch,
            testTag = A11yTags.NAV_SEARCH,
            onClick = {
                if (!isSearch) {
                    nav.navigate("search")
                }
            }
        )
        BottomNavItem(
            label = "Library",
            icon = Icons.Default.Layers,
            selected = isLibrary,
            testTag = A11yTags.NAV_LIBRARY,
            onClick = {
                if (!isLibrary) {
                    nav.navigate("library")
                }
            }
        )
        BottomNavItem(
            label = "History",
            icon = Icons.Default.History,
            selected = isHistory,
            testTag = A11yTags.NAV_HISTORY,
            onClick = {
                if (!isHistory) {
                    nav.navigate("history")
                }
            }
        )
        BottomNavItem(
            label = "Settings",
            icon = Icons.Default.Tune,
            selected = isSettings,
            testTag = A11yTags.NAV_SETTINGS,
            onClick = {
                if (!isSettings) {
                    nav.navigate("settings")
                }
            }
        )
    }
}

@Composable
private fun BottomNavItem(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    selected: Boolean,
    testTag: String,
    onClick: () -> Unit
) {
    val ledger = LocalLedgerColors.current
    val color = if (selected) ledger.accentIcon else ledger.textSubtle
    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .testTag(testTag)
            .padding(horizontal = 16.dp, vertical = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Icon(icon, contentDescription = label, tint = color, modifier = Modifier.size(24.dp))
        Text(
            text = label,
            fontSize = 11.sp,
            fontWeight = if (selected) FontWeight.Medium else FontWeight.Normal,
            color = color
        )
    }
}

@Composable
fun Header(
    title: String,
    nav: NavHostController,
    /** Slot for a per-screen control, e.g. ArtistScreen's favorite star. */
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = { nav.popBackStack() }) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back")
        }
        Text(title, fontSize = 20.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
        trailing?.invoke()
        FeedbackButton(nav)
        CastButton()
        // Back only unwinds one step; from a playlist four levels deep that's tedious.
        IconButton(onClick = { nav.popBackStack("home", inclusive = false) }) {
            Icon(Icons.Default.Home, "Home")
        }
    }
}

/**
 * Section heading. [divided] draws a rule above it so the home screen's sections read as
 * distinct blocks rather than one continuous list; the first section on a screen omits it.
 */
@Composable
internal fun SectionHeader(text: String, divided: Boolean = false) {
    Column {
        if (divided) {
            Spacer(Modifier.height(20.dp))
            HorizontalDivider(color = Color.White.copy(alpha = 0.10f))
        }
        Text(
            text.uppercase(),
            fontSize = 12.sp,
            color = MaterialTheme.colorScheme.primary.copy(alpha = 0.85f),
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.2.sp,
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 8.dp)
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun RowItem(
    title: String,
    subtitle: String? = null,
    artUrl: String? = null,
    tags: List<TagRef> = emptyList(),
    onTagClick: ((String) -> Unit)? = null,
    trailing: String? = null,
    /** A second, dimmer line under [trailing] — e.g. History's "last played" timestamp. */
    trailingSecondary: String? = null,
    /** Slot for a control that isn't part of the row's own click target, e.g. a heart. */
    trailingContent: (@Composable () -> Unit)? = null,
    show: ShowSummary? = null,
    artistName: String? = null,
    date: String? = null,
    venue: String? = null,
    showArtwork: Boolean = (artUrl != null || show != null || (date != null && artistName != null)),
    modifier: Modifier = Modifier,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit,
) {
    val clickModifier = if (onLongClick != null) {
        Modifier.combinedClickable(onClick = onClick, onLongClick = onLongClick)
    } else {
        Modifier.clickable(onClick = onClick)
    }
    Row(
        modifier
            .fillMaxWidth()
            .then(clickModifier)
            .padding(start = 16.dp, end = if (trailingContent != null) 4.dp else 16.dp, top = 10.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        // Rows without artwork (playlists, account actions) shouldn't reserve the slot.
        if (showArtwork) {
            ShowArtwork(
                artUrl = artUrl ?: show?.artUrl,
                show = show,
                artistName = artistName ?: show?.artist?.name,
                date = date ?: show?.date ?: title.takeIf { it.matches(Regex("""\d{4}-\d{2}-\d{2}""")) },
                venue = venue ?: show?.venue ?: subtitle?.ifBlank { null },
                modifier = Modifier.size(48.dp).clip(RoundedCornerShape(6.dp)),
            )
            Spacer(Modifier.width(12.dp))
        }
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                if (tags.isNotEmpty()) {
                    Spacer(Modifier.width(6.dp))
                    tags.sortedByDescending { it.priority }.take(2).forEach { tag ->
                        TagBadge(tag, onClick = if (onTagClick != null) { { onTagClick(tag.name) } } else null)
                    }
                }
            }
            if (!subtitle.isNullOrBlank()) Text(subtitle, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
        }
        if (trailing != null) {
            Column(horizontalAlignment = Alignment.End) {
                Text(trailing, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (trailingSecondary != null) {
                    Text(trailingSecondary, fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f))
                }
            }
        }
        trailingContent?.invoke()
    }
}

@Composable
internal fun Loading() {
    Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) {
        CircularProgressIndicator()
    }
}

@Composable
internal fun ErrorText(t: Throwable) {
    Text(
        "Couldn't load: ${t.message}",
        color = MaterialTheme.colorScheme.error,
        modifier = Modifier.padding(16.dp)
    )
}

/** Collapses the load/loading/error scaffold every detail screen repeats: nothing while
 *  [result] is in flight (null), [ErrorText] on failure, [content] once it resolves. */
@Composable
internal fun <T> Loaded(result: Result<T>?, content: @Composable (T) -> Unit) {
    when (result) {
        null -> Loading()
        else -> result.fold(onSuccess = { content(it) }, onFailure = { ErrorText(it) })
    }
}

/** [Loaded]'s form for a section embedded in a longer [androidx.compose.foundation.lazy.LazyListScope.item]
 *  list, which can't wrap itself in its own [Loading]/[ErrorText] outside the list. */
private fun <T> androidx.compose.foundation.lazy.LazyListScope.loaded(
    result: Result<T>?,
    content: androidx.compose.foundation.lazy.LazyListScope.(T) -> Unit,
) {
    when (result) {
        null -> item { Loading() }
        else -> result.fold(onSuccess = { content(it) }, onFailure = { item { ErrorText(it) } })
    }
}

internal fun <T> androidx.compose.foundation.lazy.LazyListScope.loadedWithRetry(
    result: Result<T>?,
    onRetry: () -> Unit,
    content: androidx.compose.foundation.lazy.LazyListScope.(T) -> Unit,
) {
    when (result) {
        null -> item { Loading() }
        else -> result.fold(
            onSuccess = { content(it) },
            onFailure = { 
                item { 
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(vertical = 16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        ErrorText(it)
                        Button(onClick = onRetry) {
                            Text("Retry")
                        }
                    }
                } 
            }
        )
    }
}

// ---------------------------------------------------------------- helpers

/**
 * Debounced search across every backend. produceState cancels the previous coroutine
 * whenever [term] changes, so the delay collapses a burst of keystrokes into one request.
 * [searchAll] already degrades per backend on failure, so this doesn't need a `runCatching`
 * of its own — [SearchHits.failed] carries what didn't answer.
 */
@Composable
internal fun searchFor(term: String): State<SearchHits?> =
    produceState<SearchHits?>(initialValue = null, key1 = term) {
        if (term.length < 3) {
            value = null
            return@produceState
        }
        value = null
        delay(300)
        value = searchAll(term)
    }

/** Runs [block] once per [key], exposing null while in flight. */
@Composable
internal fun <T> loadOnce(key: Any = Unit, block: suspend () -> T): State<Result<T>?> =
    produceState<Result<T>?>(initialValue = null, key1 = key) {
        value = runCatching { block() }
    }
