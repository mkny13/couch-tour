package dev.mike.couchtour

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Mirrors the sync Worker's cap on `diagnosticsTail` (sync/src/index.ts); the Worker rejects more. */
internal const val BUG_REPORT_MAX_TAIL_CHARS = 30_000

/**
 * An in-app bug report (#902, D-feedback). It is POSTed to the sync Worker, which files the
 * GitHub issue with its own token, so the reporter needs no GitHub account.
 */
data class BugReport(
    val title: String,
    val description: String,
    val appVersion: String,
    val device: String,
    val osVersion: String,
    val screen: String,
    val diagnosticsSummary: String = "",
    val diagnosticsTail: String = "",
    val channel: String = "",
) {
    @Serializable
    private data class Wire(
        val title: String,
        val description: String,
        val platform: String,
        val appVersion: String,
        val device: String,
        val osVersion: String,
        val screen: String,
        val channel: String,
        val diagnosticsSummary: String,
        val diagnosticsTail: String,
    )

    fun toRequestJson(): String = Json.encodeToString(
        Wire(
            title, description, "Android", appVersion, device, osVersion, screen, channel,
            truncateSummary(diagnosticsSummary, 2000),
            // Keep the newest lines: the tail's end is where the failure is.
            diagnosticsTail.takeLast(BUG_REPORT_MAX_TAIL_CHARS),
        )
    )

    /** What lands on the clipboard if submitting fails, so the report can be filed by hand. */
    fun toClipboardText(): String = buildString {
        appendLine(title)
        appendLine()
        appendLine(description)
        appendLine()
        appendLine("Platform: Android")
        appendLine("App version: $appVersion")
        appendLine("Device: $device")
        appendLine("OS: $osVersion")
        appendLine("Screen: $screen")
        if (diagnosticsSummary.isNotBlank()) { appendLine(); appendLine(diagnosticsSummary) }
        if (diagnosticsTail.isNotBlank()) { appendLine(); appendLine(diagnosticsTail) }
    }
}

@Serializable
data class FeedbackResult(val number: Int, val url: String)
