package dev.mike.couchtour

import android.app.DownloadManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.os.Environment
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.edit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException

@Serializable
data class GitHubAsset(
    val name: String,
    @SerialName("browser_download_url") val browserDownloadUrl: String,
)

@Serializable
data class GitHubRelease(
    @SerialName("tag_name") val tagName: String,
    val name: String? = null,
    val body: String? = null,
    val prerelease: Boolean = false,
    val draft: Boolean = false,
    val assets: List<GitHubAsset> = emptyList(),
)

data class AvailableUpdate(
    val tagName: String,
    val releaseNotes: String,
    val apkName: String,
    val apkUrl: String,
)

fun interface ApkDownloader {
    fun enqueue(url: String, fileName: String, tagName: String): Long
}

private class SystemApkDownloader(private val context: Context) : ApkDownloader {
    override fun enqueue(url: String, fileName: String, tagName: String): Long {
        val dm = context.getSystemService(Context.DOWNLOAD_SERVICE) as? DownloadManager ?: return -1L
        val request = DownloadManager.Request(Uri.parse(url))
            .setTitle("Couch Tour $tagName")
            .setDescription("Downloading update")
            .setMimeType("application/vnd.android.package-archive")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, fileName)
        return dm.enqueue(request)
    }
}

internal class AppUpdaterClient(
    private val prefs: SharedPreferences,
    private val httpClient: OkHttpClient = OkHttpClient(),
    private val baseUrl: String = GITHUB_API_BASE_URL,
    private val applicationId: String = BuildConfig.APPLICATION_ID,
    private val currentVersionName: String = BuildConfig.VERSION_NAME,
    private val clock: () -> Long = System::currentTimeMillis,
    private val downloader: ApkDownloader,
    private val startupGate: StartupGate? = null,
) {
    private val json = Json { ignoreUnknownKeys = true }

    private val _availableUpdate = MutableStateFlow<AvailableUpdate?>(null)
    val availableUpdate: StateFlow<AvailableUpdate?> = _availableUpdate.asStateFlow()

    private val _manualStatus = MutableStateFlow<String?>(null)
    val manualStatus: StateFlow<String?> = _manualStatus.asStateFlow()

    suspend fun checkOnLaunch() {
        startupGate?.await()
        checkForUpdates(manual = false)
    }

    suspend fun checkManually() {
        checkForUpdates(manual = true)
    }

    fun downloadUpdate(update: AvailableUpdate) {
        downloader.enqueue(update.apkUrl, update.apkName, update.tagName)
        _availableUpdate.value = null
        if (_manualStatus.value != null) {
            _manualStatus.value = "Downloading ${update.tagName}…"
        }
    }

    fun skipVersion(tagName: String) {
        prefs.edit { putString(KEY_SKIPPED_TAG, tagName) }
        if (_availableUpdate.value?.tagName == tagName) {
            _availableUpdate.value = null
        }
    }

    fun dismissUpdate() {
        _availableUpdate.value = null
    }

    private suspend fun checkForUpdates(manual: Boolean) {
        val nowMs = clock()
        if (!manual) {
            val lastCheckMs = prefs.getLong(KEY_LAST_CHECK_MS, 0L)
            if (lastCheckMs > 0L && (nowMs - lastCheckMs) < CHECK_INTERVAL_MS) {
                return
            }
        } else {
            _manualStatus.value = "Checking…"
        }

        val result = withContext(Dispatchers.IO) {
            fetchAndSelectUpdate(nowMs, manual)
        }

        when (result) {
            is CheckResult.UpdateFound -> {
                _availableUpdate.value = result.update
                if (manual) {
                    _manualStatus.value = "Update available: ${result.update.tagName}"
                }
            }
            CheckResult.UpToDate -> {
                if (manual) {
                    _manualStatus.value = "Up to date"
                }
            }
            is CheckResult.Error -> {
                if (manual) {
                    _manualStatus.value = result.message
                }
            }
        }
    }

    private fun fetchAndSelectUpdate(nowMs: Long, manual: Boolean): CheckResult {
        val request = Request.Builder()
            .url("${baseUrl.trimEnd('/')}$RELEASES_PATH")
            .header("Accept", "application/vnd.github+json")
            .get()
            .build()

        return try {
            httpClient.newCall(request).execute().use { response ->
                prefs.edit { putLong(KEY_LAST_CHECK_MS, nowMs) }
                if (response.code == 403 || response.code == 429) {
                    return CheckResult.Error("GitHub rate limit reached — try again later")
                }
                if (!response.isSuccessful) {
                    return CheckResult.Error("Update check failed (HTTP ${response.code})")
                }
                val body = response.body.string()
                val releases = json.decodeFromString<List<GitHubRelease>>(body)
                val includePrereleases = applicationId == BETA_APPLICATION_ID

                val newest = releases
                    .asSequence()
                    .filter { !it.draft && (includePrereleases || !it.prerelease) }
                    .mapNotNull { release ->
                        val parsed = parseVersion(release.tagName) ?: return@mapNotNull null
                        release to parsed
                    }
                    .maxWithOrNull { a, b -> compareVersions(a.second, b.second) }
                    ?.first
                    ?: return CheckResult.UpToDate

                if (!isNewerVersion(newest.tagName, currentVersionName)) {
                    return CheckResult.UpToDate
                }

                val apkAsset = selectApkAsset(newest) ?: return CheckResult.UpToDate

                if (!manual && prefs.getString(KEY_SKIPPED_TAG, null) == newest.tagName) {
                    return CheckResult.UpToDate
                }

                val notes = newest.body?.trim().orEmpty()
                    .ifEmpty { "A new version of Couch Tour is ready to download." }

                CheckResult.UpdateFound(
                    AvailableUpdate(
                        tagName = newest.tagName,
                        releaseNotes = notes,
                        apkName = apkAsset.name,
                        apkUrl = apkAsset.browserDownloadUrl,
                    )
                )
            }
        } catch (_: IOException) {
            CheckResult.Error("Couldn't check for updates — check your connection")
        } catch (_: Exception) {
            CheckResult.Error("Couldn't read release info from GitHub")
        }
    }

    private sealed interface CheckResult {
        data class UpdateFound(val update: AvailableUpdate) : CheckResult
        data object UpToDate : CheckResult
        data class Error(val message: String) : CheckResult
    }

    companion object {
        const val GITHUB_API_BASE_URL = "https://api.github.com"
        const val RELEASES_PATH = "/repos/mkny13/couch-tour/releases"
        const val BETA_APPLICATION_ID = "dev.mike.couchtour.beta"
        const val CHECK_INTERVAL_MS = 24L * 60L * 60L * 1000L

        private const val KEY_LAST_CHECK_MS = "last_check_ms"
        private const val KEY_SKIPPED_TAG = "skipped_tag"

        internal fun parseVersion(raw: String): List<Int>? {
            val cleaned = raw.trim()
                .removePrefix("v")
                .removePrefix("V")
                .substringBefore('-')
            if (cleaned.isEmpty()) return null
            val parts = cleaned.split('.')
            val numbers = ArrayList<Int>(parts.size)
            for (part in parts) {
                val n = part.toIntOrNull() ?: return null
                numbers.add(n)
            }
            return numbers
        }

        internal fun compareVersions(a: List<Int>, b: List<Int>): Int {
            val maxLen = maxOf(a.size, b.size)
            for (i in 0 until maxLen) {
                val av = a.getOrElse(i) { 0 }
                val bv = b.getOrElse(i) { 0 }
                if (av != bv) return av.compareTo(bv)
            }
            return 0
        }

        fun isNewerVersion(candidateTag: String, currentVersionName: String): Boolean {
            val candidate = parseVersion(candidateTag) ?: return false
            val current = parseVersion(currentVersionName) ?: return false
            return compareVersions(candidate, current) > 0
        }

        internal fun selectApkAsset(release: GitHubRelease): GitHubAsset? {
            val expectedName = "couch-tour-${release.tagName}.apk"
            return release.assets.firstOrNull { it.name.equals(expectedName, ignoreCase = true) }
                ?: release.assets.firstOrNull { it.name.endsWith(".apk", ignoreCase = true) }
        }
    }
}

private const val UPDATER_PREFS = "app_updater"

/**
 * Checks GitHub Releases for newer Android APKs and hands downloads off to [DownloadManager].
 *
 * Uses `DownloadManager` with `VISIBILITY_VISIBLE_NOTIFY_COMPLETED` so the user installs manually
 * from the system notification — `REQUEST_INSTALL_PACKAGES` is intentionally omitted.
 */
object AppUpdater {
    private var client: AppUpdaterClient? = null
    private val emptyUpdate = MutableStateFlow<AvailableUpdate?>(null)
    private val emptyStatus = MutableStateFlow<String?>(null)

    val availableUpdate: StateFlow<AvailableUpdate?>
        get() = client?.availableUpdate ?: emptyUpdate

    val manualStatus: StateFlow<String?>
        get() = client?.manualStatus ?: emptyStatus

    fun init(context: Context) {
        val appContext = context.applicationContext
        val prefs = appContext.getSharedPreferences(UPDATER_PREFS, Context.MODE_PRIVATE)
        client = AppUpdaterClient(
            prefs = prefs,
            downloader = SystemApkDownloader(appContext),
            startupGate = CouchTourApp.startupGate,
        )
    }

    suspend fun checkOnLaunch() {
        client?.checkOnLaunch()
    }

    suspend fun checkManually() {
        client?.checkManually()
    }

    fun downloadUpdate(update: AvailableUpdate) {
        client?.downloadUpdate(update)
    }

    fun skipVersion(tagName: String) {
        client?.skipVersion(tagName)
    }

    fun dismissUpdate() {
        client?.dismissUpdate()
    }
}

@Composable
fun UpdateAvailableDialog(
    update: AvailableUpdate,
    onDownload: () -> Unit,
    onSkipVersion: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Update available: ${update.tagName}") },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 260.dp)
                    .verticalScroll(rememberScrollState())
            ) {
                Text(update.releaseNotes)
            }
        },
        confirmButton = {
            TextButton(onClick = onDownload) {
                Text("Download")
            }
        },
        dismissButton = {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = onSkipVersion) {
                    Text("Skip this version")
                }
                TextButton(onClick = onDismiss) {
                    Text("Dismiss")
                }
            }
        },
    )
}
