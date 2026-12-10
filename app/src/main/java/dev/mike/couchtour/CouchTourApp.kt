package dev.mike.couchtour

import android.app.Application
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Coordinates startup network ordering: non-essential startup loads (AppUpdater, Home
 * discovery, launch sync pull, and VolumeLeveler measurement) await this gate until
 * Now Playing restore finishes (or fails).
 */
class StartupGate(initiallyOpen: Boolean = false) {
    private val _ready = MutableStateFlow(initiallyOpen)
    val ready: StateFlow<Boolean> = _ready.asStateFlow()

    @Volatile
    private var deferred = CompletableDeferred<Unit>().apply {
        if (initiallyOpen) complete(Unit)
    }

    suspend fun await() {
        deferred.await()
    }

    fun complete() {
        deferred.complete(Unit)
        _ready.value = true
    }

    fun reset() {
        deferred = CompletableDeferred()
        _ready.value = false
    }
}

class CouchTourApp : Application() {
    val startupGate = StartupGate(initiallyOpen = false)
    lateinit var resumeCache: ResumeCache
        private set

    override fun onCreate() {
        super.onCreate()
        instance = this
        startupGate.reset()
        resumeCache = ResumeCache(this)
        CrashCapture.install(this)
        DiagnosticsLog.init(this)
        detectPreviousCrash()
        // Restore the session before any screen or the playback service issues a request.
        Session.init(this)
        // Before the playback service, which records listens into its queue (#1051).
        ListenBrainz.init(this)
        CuratedMatches.init(this)
        HeuristicMatches.init(this)
        Favorites.init(this)
        LikedTracks.init(this)
        FavoriteShows.init(this)
        ExternalSourcesStore.init(this)
        PlaybackSettings.init(this)
        ThemeSettings.init(this)
        FeedbackSettings.init(this)
        // Asynchronous and best-effort: the playback service picks Cast up whenever it
        // turns up, and never, on a device without Play services.
        Casting.init(this)

        SyncApi.applyConfiguredBaseUrl(this)
        SyncSession.init(this)
        AppUpdater.init(this)
        schedulePeriodicSync(this)
    }

    internal fun detectPreviousCrash(scope: CoroutineScope = CoroutineScope(Dispatchers.IO)): Job {
        return scope.launch(Dispatchers.IO) {
            CrashCapture.detectPreviousCrash()
        }
    }

    companion object {
        @Volatile
        internal var instance: CouchTourApp? = null
            private set

        private val openGate = StartupGate(initiallyOpen = true)

        internal val startupGate: StartupGate
            get() = instance?.startupGate ?: openGate

        internal fun resumeCache(context: android.content.Context): ResumeCache =
            instance?.resumeCache ?: ResumeCache(context.applicationContext)
    }
}
