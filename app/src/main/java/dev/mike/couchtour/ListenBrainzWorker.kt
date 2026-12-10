package dev.mike.couchtour

import android.content.Context
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

/**
 * Sends queued ListenBrainz listens (D386, #1051) whenever there's a network, so plays made
 * offline arrive later. Unique work: a new listen while a drain (or its backoff) is pending
 * joins that run rather than stacking another.
 */
class ListenBrainzWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        if (!ListenBrainz.isInitialized) ListenBrainz.init(applicationContext)
        val settings = ListenBrainz.settings
        val token = settings.token
        if (!settings.enabled || token == null) return Result.success()
        val previous = inputData.getLong(KEY_BACKOFF_MS, 0L)
        val outcome = withContext(Dispatchers.IO) {
            drainOnce(ListenBrainz.queue, ListenBrainz.client, token, previous) { line ->
                DiagnosticsLog.log("listenbrainz.drop", "detail" to line)
            }
        }
        ListenBrainz.refresh()
        DiagnosticsLog.log(
            "listenbrainz.drain",
            "submitted" to outcome.submitted,
            "pending" to ListenBrainz.queue.size(),
            "retryInMs" to outcome.nextDelayMs,
            "unauthorized" to outcome.tokenInvalid,
        )
        when {
            // Entries stay queued; they go out once the user fixes the token (setToken reschedules).
            outcome.tokenInvalid -> ListenBrainz.markTokenInvalid()
            outcome.nextDelayMs > 0 -> scheduleRetry(applicationContext, outcome.nextDelayMs)
        }
        return Result.success()
    }

    companion object {
        const val WORK_NAME = "listenbrainz-drain"
        internal const val KEY_BACKOFF_MS = "backoff_ms"
        private const val TAG = "ListenBrainzWorker"

        private fun request(delayMs: Long) = OneTimeWorkRequestBuilder<ListenBrainzWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
            .setInputData(workDataOf(KEY_BACKOFF_MS to delayMs))
            .build()

        fun enqueue(context: Context) = submit(context, ExistingWorkPolicy.KEEP, 0)

        /** Called from inside the running worker, so KEEP would drop it; append runs it after. */
        internal fun scheduleRetry(context: Context, delayMs: Long) =
            submit(context, ExistingWorkPolicy.APPEND_OR_REPLACE, delayMs)

        private fun submit(context: Context, policy: ExistingWorkPolicy, delayMs: Long) {
            try {
                WorkManager.getInstance(context.applicationContext)
                    .enqueueUniqueWork(WORK_NAME, policy, request(delayMs))
            } catch (e: Exception) {
                // WorkManager may be uninitialized in Robolectric tests that don't test it.
                Log.w(TAG, "Could not enqueue ListenBrainz drain", e)
            }
        }
    }
}
