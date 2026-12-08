package dev.mike.couchtour

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.Icon
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Settings screen matching the Ledger handoff:
 * Grouped sections (APPEARANCE, PLAYBACK, SYNC, ACCOUNT, ABOUT)
 * with toggle switches, value rows with chevron, and live sync status.
 */
@Composable
fun SettingsScreen(vm: PlayerViewModel, nav: NavHostController) {
    val ledger = LocalLedgerColors.current
    val scope = rememberCoroutineScope()
    val scrollState = rememberScrollState()

    val gapless by PlaybackSettings.gapless.collectAsState()
    val currentQuality by PlaybackSettings.audioQuality.collectAsState()
    var showQualityDialog by remember { mutableStateOf(false) }
    val isPaired by SyncSession.paired.collectAsState()
    val lastSyncedAt by SyncSession.lastSyncedAt.collectAsState()
    val isSyncing by SyncSession.syncing.collectAsState()
    val username by Session.username.collectAsState()
    val skipFiller by PlaybackSettings.skipFiller.collectAsState()
    val levelVolume by PlaybackSettings.levelVolume.collectAsState()
    var showSignOutDialog by remember { mutableStateOf(false) }

    var diagnosticsValue by remember { mutableStateOf("") }
    LaunchedEffect(nav.currentBackStackEntry) {
        withContext(Dispatchers.IO) {
            val count = DiagnosticsLog.countEntries()
            val bytes = DiagnosticsLog.onDiskBytes()
            diagnosticsValue = formatDiagnosticsSummary(count, bytes)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(ledger.appBackground)
            .verticalScroll(scrollState)
            .padding(bottom = 32.dp)
    ) {
        // Header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 14.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "Settings",
                fontSize = 22.sp,
                fontWeight = FontWeight.Medium,
                letterSpacing = (-0.01).sp,
                color = ledger.textPrimary,
            )
            FeedbackButton(
                nav = nav,
                modifier = Modifier.size(36.dp),
                iconSize = 20.dp,
                tint = ledger.textMuted
            )
        }

        // APPEARANCE Section
        SectionEyebrow("APPEARANCE")
        val currentTheme by ThemeSettings.themeMode.collectAsState()
        var showThemeDialog by remember { mutableStateOf(false) }
        SettingsValueRow(
            label = "Theme",
            value = when (currentTheme) {
                ThemeMode.AUTO -> "Auto (system default)"
                ThemeMode.LIGHT -> "Light"
                ThemeMode.DARK -> "Dark"
            },
            onClick = { showThemeDialog = true }
        )
        if (showThemeDialog) {
            ThemePickerDialog(
                currentMode = currentTheme,
                onDismiss = { showThemeDialog = false },
                onSelect = {
                    ThemeSettings.setThemeMode(it)
                    showThemeDialog = false
                }
            )
        }

        Spacer(modifier = Modifier.height(14.dp))

        // PLAYBACK Section
        SectionEyebrow("PLAYBACK")
        SettingsToggleRow(
            label = "Skip filler tracks",
            checked = skipFiller,
            onCheckedChange = { PlaybackSettings.setSkipFiller(it) }
        )
        SettingsToggleRow(
            label = "Gapless playback",
            checked = gapless,
            onCheckedChange = { PlaybackSettings.setGapless(it) }
        )
        SettingsToggleRow(
            label = "Level volume across sources",
            checked = levelVolume,
            onCheckedChange = { PlaybackSettings.setLevelVolume(it) },
            help = "Evens out loudness across shows and tapes. " +
                "Measures each source once in the background (some data and battery the " +
                "first time it plays); doesn't apply while casting.",
        )
        var loudnessCleared by remember { mutableStateOf(false) }
        SettingsActionRow(
            label = "Clear measured loudness",
            status = if (loudnessCleared) "Cleared" else null,
            onClick = {
                vm.clearMeasuredLoudness()
                loudnessCleared = true
            }
        )
        SettingsValueRow(
            label = "Audio quality",
            value = when (currentQuality) {
                AudioQuality.LOSSLESS -> "FLAC (lossless)"
                AudioQuality.COMPRESSED -> "MP3"
            },
            onClick = { showQualityDialog = true }
        )
        if (showQualityDialog) {
            AudioQualityPickerDialog(
                currentQuality = currentQuality,
                onDismiss = { showQualityDialog = false },
                onSelect = {
                    PlaybackSettings.setAudioQuality(it)
                    showQualityDialog = false
                }
            )
        }

        Spacer(modifier = Modifier.height(14.dp))

        // SYNC Section
        SectionEyebrow("SYNC")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { nav.navigate("sync") }
                .padding(horizontal = 20.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                Icons.Default.Sync,
                contentDescription = "Sync",
                tint = ledger.accentBase,
                modifier = Modifier.size(18.dp)
            )
            Spacer(modifier = Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = if (isPaired) "Synced with desktop" else "Pair device to sync",
                    fontSize = 15.sp,
                    color = ledger.textPrimary
                )
                Text(
                    text = if (lastSyncedAt > 0) relativeTime(lastSyncedAt) else if (isPaired) "Ready" else "Unpaired",
                    fontSize = 12.sp,
                    color = ledger.textSubtle,
                    modifier = Modifier
                        .padding(top = 1.dp)
                        .testTag(A11yTags.SETTINGS_SYNC_STATUS)
                )
            }
            Text(
                text = if (isSyncing) "Syncing…" else if (isPaired) "Sync now" else "Pair",
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                color = ledger.accentIcon,
                modifier = Modifier
                    .testTag(A11yTags.SETTINGS_SYNC_ACTION)
                    .clickable {
                        if (isPaired) {
                            scope.launch { SyncSession.sync(vm.progressDao) }
                        } else {
                            nav.navigate("sync")
                        }
                    }
                    .padding(vertical = 4.dp)
            )
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .height(1.dp)
                .background(ledger.listDivider)
        )

        Spacer(modifier = Modifier.height(14.dp))

        // ACCOUNT Section
        SectionEyebrow("ACCOUNT")
        SettingsValueRow(
            label = if (!username.isNullOrEmpty()) "Signed in" else "phish.in Account",
            value = username ?: "Sign in",
            onClick = {
                if (username.isNullOrEmpty()) {
                    nav.navigate("login")
                } else {
                    showSignOutDialog = true
                }
            }
        )

        Spacer(modifier = Modifier.height(14.dp))

        // ABOUT Section
        SectionEyebrow("ABOUT")
        SettingsValueRow(
            label = "Version",
            value = BuildConfig.VERSION_NAME,
            showChevron = false,
            onClick = {}
        )
        val updateStatus by AppUpdater.manualStatus.collectAsState()
        SettingsActionRow(
            label = "Check for updates",
            status = updateStatus,
            onClick = { scope.launch { AppUpdater.checkManually() } },
        )
        SettingsValueRow(
            label = "Show & tape data",
            value = "phish.in · relisten.net",
            showChevron = false,
            onClick = {}
        )
        SettingsValueRow(
            label = "Diagnostics",
            value = diagnosticsValue,
            showChevron = true,
            onClick = { nav.navigate("diagnostics") }
        )
        val includeDiagnostics by FeedbackSettings.includeDiagnostics.collectAsState()
        SettingsToggleRow(
            label = "Include diagnostics",
            checked = includeDiagnostics,
            onCheckedChange = { FeedbackSettings.setIncludeDiagnostics(it) },
            help = "Copies the recent app log to your clipboard and adds a summary to Feedback issues. Stays on this device.",
        )
    }

    if (showSignOutDialog) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { showSignOutDialog = false },
            title = { Text("Log out") },
            text = { Text("Signed in as $username. Do you want to log out of your phish.in account?") },
            confirmButton = {
                androidx.compose.material3.TextButton(
                    onClick = {
                        showSignOutDialog = false
                        Session.logout()
                    }
                ) {
                    Text("Log out")
                }
            },
            dismissButton = {
                androidx.compose.material3.TextButton(onClick = { showSignOutDialog = false }) {
                    Text("Cancel")
                }
            }
        )
    }
}

/**
 * The audio-quality radio dialog (#141), mirroring [ThemePickerDialog]'s structure —
 * pick on tap, no confirm button.
 */
@Composable
private fun AudioQualityPickerDialog(
    currentQuality: AudioQuality,
    onDismiss: () -> Unit,
    onSelect: (AudioQuality) -> Unit,
) {
    val ledger = LocalLedgerColors.current
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Audio quality") },
        text = {
            Column {
                listOf(
                    AudioQuality.LOSSLESS to "FLAC (lossless, where available)",
                    AudioQuality.COMPRESSED to "MP3",
                ).forEach { (quality, label) ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .selectable(
                                selected = (quality == currentQuality),
                                onClick = { onSelect(quality) },
                                role = Role.RadioButton,
                            )
                            .padding(vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(
                            selected = (quality == currentQuality),
                            onClick = null,
                        )
                        Spacer(Modifier.width(12.dp))
                        Text(text = label, fontSize = 15.sp, color = ledger.textPrimary)
                    }
                }
                Text(
                    text = "phish.in shows stream MP3; FLAC applies to tapes that provide it.",
                    fontSize = 12.sp,
                    color = ledger.textSubtle,
                    modifier = Modifier.padding(top = 4.dp)
                )
            }
        },
        confirmButton = {},
        dismissButton = {
            androidx.compose.material3.TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        }
    )
}

@Composable
private fun SectionEyebrow(title: String) {
    val ledger = LocalLedgerColors.current
    Text(
        text = title,
        fontSize = 11.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 1.4.sp,
        color = ledger.textSubtle,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 6.dp)
    )
}

@Composable
private fun SettingsValueRow(
    label: String,
    value: String,
    showChevron: Boolean = true,
    onClick: () -> Unit
) {
    val ledger = LocalLedgerColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 20.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = label,
                fontSize = 15.sp,
                color = ledger.textPrimary,
                modifier = Modifier.weight(1f)
            )
            Text(
                text = value,
                fontSize = 14.sp,
                color = ledger.textMuted
            )
            if (showChevron) {
                Spacer(modifier = Modifier.width(4.dp))
                Icon(
                    Icons.AutoMirrored.Filled.KeyboardArrowRight,
                    contentDescription = null,
                    tint = ledger.textSubtle,
                    modifier = Modifier.size(16.dp)
                )
            }
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(1.dp)
                .background(ledger.listDivider)
        )
    }
}

@Composable
private fun SettingsToggleRow(
    label: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    help: String? = null,
) {
    val ledger = LocalLedgerColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = label,
                fontSize = 15.sp,
                color = ledger.textPrimary,
                modifier = Modifier.weight(1f)
            )
            Switch(
                checked = checked,
                onCheckedChange = onCheckedChange,
                colors = SwitchDefaults.colors(
                    checkedThumbColor = if (ledger.isDark) Color(0xFFF3F5FE) else Color(0xFFFFFFFF),
                    checkedTrackColor = ledger.accentBase,
                    uncheckedThumbColor = ledger.textSubtle,
                    uncheckedTrackColor = ledger.cardSurface,
                )
            )
        }
        help?.let {
            Text(
                text = it,
                fontSize = 12.sp,
                color = ledger.textSubtle,
                modifier = Modifier.padding(top = 1.dp, bottom = 6.dp)
            )
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(1.dp)
                .background(ledger.listDivider)
        )
    }
}

@Composable
private fun SettingsActionRow(
    label: String,
    status: String? = null,
    onClick: () -> Unit,
) {
    val ledger = LocalLedgerColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 20.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = label,
                fontSize = 15.sp,
                color = ledger.textPrimary,
                modifier = Modifier.weight(1f)
            )
            if (status != null) {
                Text(
                    text = status,
                    fontSize = 14.sp,
                    color = ledger.textMuted
                )
            }
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(1.dp)
                .background(ledger.listDivider)
        )
    }
}
