package dev.mike.couchtour

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ExternalSourcesStoreTest {
    private val app get() = ApplicationProvider.getApplicationContext<Application>()
    private val archive = ExternalSourceRef.Archive("stnickspicks2024.flac16")
    private val m3u = ExternalSourceRef.M3u("https://example.com/lists/christmas.m3u")

    @Before
    fun setUp() {
        ExternalSourcesStore.init(app)
        ExternalSourcesStore.clearForTest()
    }

    @Test
    fun `opening a source records it unsaved`() {
        val r = ExternalSourcesStore.upsert(archive, "Saint Nick", now = 5L)
        assertEquals("archive:stnickspicks2024.flac16", r.queueKey)
        assertEquals("archive", r.kind)
        assertEquals("stnickspicks2024.flac16", r.value)
        assertFalse(r.saved)
        assertEquals(5L, r.addedAt)
        assertTrue(ExternalSourcesStore.saved().isEmpty())
    }

    @Test
    fun `reopening keeps saved and addedAt but refreshes the title`() {
        ExternalSourcesStore.upsert(archive, "Old", now = 1L)
        ExternalSourcesStore.setSaved("archive:stnickspicks2024.flac16", true)
        val again = ExternalSourcesStore.upsert(archive, "New", now = 99L)
        assertTrue(again.saved)
        assertEquals(1L, again.addedAt)
        assertEquals("New", again.title)
        assertEquals(1, ExternalSourcesStore.records.value.size)
    }

    @Test
    fun `save and unsave flip the flag and the library list`() {
        val key = ExternalSourcesStore.upsert(m3u, "Christmas").queueKey
        ExternalSourcesStore.setSaved(key, true)
        assertEquals(listOf(key), ExternalSourcesStore.saved().map { it.queueKey })
        ExternalSourcesStore.setSaved(key, false)
        assertTrue(ExternalSourcesStore.saved().isEmpty())
        // Unsaved rows stay so m3u: resume can still map the hash back to its URL.
        assertEquals(m3u.url, ExternalSourcesStore.record(key)?.value)
    }

    @Test
    fun `m3u hash resolves back to its url and an unknown hash does not`() {
        val key = ExternalSourcesStore.upsert(m3u, "Christmas").queueKey
        assertEquals(m3uQueueKey(m3u.url), key)
        assertEquals(m3u.url, ExternalSourcesStore.m3uUrlFor(key))
        assertNull(ExternalSourcesStore.m3uUrlFor("m3u:" + "0".repeat(64)))
    }

    @Test
    fun `records survive a re-init from disk`() {
        val key = ExternalSourcesStore.upsert(m3u, "Christmas", now = 7L).queueKey
        ExternalSourcesStore.setSaved(key, true)
        ExternalSourcesStore.init(app)
        val r = ExternalSourcesStore.record(key)!!
        assertTrue(r.saved)
        assertEquals(7L, r.addedAt)
    }

    // #1087: records now sync, so a pre-sync JSON blob (no updatedAt/deletedAt) must still load.
    @Test
    fun `legacy json without sync fields decodes with updatedAt defaulting to addedAt`() {
        app.getSharedPreferences("external_sources", android.content.Context.MODE_PRIVATE).edit()
            .putString(
                "external_sources_json",
                """[{"queueKey":"m3u:abc","kind":"m3u","value":"https://x.test/a.m3u","title":"A","saved":true,"addedAt":42}]""",
            ).commit()
        ExternalSourcesStore.init(app)
        val r = ExternalSourcesStore.record("m3u:abc")!!
        assertEquals(42L, r.updatedAt)
        assertNull(r.deletedAt)
        assertEquals("https://x.test/a.m3u", ExternalSourcesStore.m3uUrlFor("m3u:abc"))
    }

    @Test
    fun `upsert and setSaved bump updatedAt so changedSince offers them for push`() {
        val key = ExternalSourcesStore.upsert(m3u, "Christmas", now = 10L).queueKey
        assertEquals(listOf(key), ExternalSourcesStore.changedSince(0L).map { it.queueKey })
        assertTrue(ExternalSourcesStore.changedSince(10L).isEmpty())
        ExternalSourcesStore.upsert(m3u, "Christmas 2", now = 20L)
        assertEquals(20L, ExternalSourcesStore.record(key)!!.updatedAt)
        assertEquals(1, ExternalSourcesStore.changedSince(10L).size)
        ExternalSourcesStore.setSaved(key, true, now = 30L)
        assertEquals(30L, ExternalSourcesStore.record(key)!!.updatedAt)
        assertEquals(1, ExternalSourcesStore.changedSince(20L).size)
    }

    @Test
    fun `a synced m3u record resolves a hash this device never opened`() {
        val key = m3uQueueKey(m3u.url)
        assertNull(ExternalSourcesStore.m3uUrlFor(key))
        assertTrue(ExternalSourcesStore.isMissingM3uRecord(key))
        ExternalSourcesStore.applyFromSync(
            listOf(ExternalSourceRecord(key, "m3u", m3u.url, "Christmas", saved = false, addedAt = 5L, updatedAt = 6L))
        )
        assertEquals(m3u.url, ExternalSourcesStore.m3uUrlFor(key))
        assertFalse(ExternalSourcesStore.isMissingM3uRecord(key))
        // A pulled row is not local work: it must not be pushed straight back.
        assertTrue(ExternalSourcesStore.changedSince(6L).isEmpty())
        // And it persists like a locally opened one.
        ExternalSourcesStore.init(app)
        assertEquals(m3u.url, ExternalSourcesStore.m3uUrlFor(key))
    }

    @Test
    fun `applyFromSync is last-write-wins on updatedAt`() {
        val key = ExternalSourcesStore.upsert(m3u, "Local", now = 100L).queueKey
        ExternalSourcesStore.applyFromSync(
            listOf(ExternalSourceRecord(key, "m3u", m3u.url, "Older", saved = true, addedAt = 1L, updatedAt = 50L))
        )
        assertEquals("Local", ExternalSourcesStore.record(key)!!.title)
        ExternalSourcesStore.applyFromSync(
            listOf(ExternalSourceRecord(key, "m3u", m3u.url, "Newer", saved = true, addedAt = 1L, updatedAt = 150L))
        )
        assertEquals("Newer", ExternalSourcesStore.record(key)!!.title)
        assertTrue(ExternalSourcesStore.record(key)!!.saved)
    }

    @Test
    fun `a pulled tombstone hides the record`() {
        val key = ExternalSourcesStore.upsert(m3u, "Christmas", now = 1L).queueKey
        ExternalSourcesStore.setSaved(key, true, now = 2L)
        ExternalSourcesStore.applyFromSync(
            listOf(ExternalSourceRecord(key, "m3u", m3u.url, "Christmas", saved = true, addedAt = 1L, updatedAt = 9L, deletedAt = 9L))
        )
        assertNull(ExternalSourcesStore.record(key))
        assertTrue(ExternalSourcesStore.saved().isEmpty())
        // Reopening revives it with a fresh write that beats the tombstone.
        ExternalSourcesStore.upsert(m3u, "Christmas", now = 20L)
        assertEquals(m3u.url, ExternalSourcesStore.m3uUrlFor(key))
        assertNull(ExternalSourcesStore.record(key)!!.deletedAt)
    }

    @Test
    fun `only an m3u key with no record is missing`() {
        assertTrue(ExternalSourcesStore.isMissingM3uRecord("m3u:" + "0".repeat(64)))
        assertFalse(ExternalSourcesStore.isMissingM3uRecord("archive:anything"))
        assertFalse(ExternalSourcesStore.isMissingM3uRecord("show:1997-11-22"))
        assertEquals("Open this playlist once on this device to resume it", M3U_MISSING_RECORD_MESSAGE)
    }
}

class ExternalQueueKeyTest {
    @Test
    fun `only archive and m3u queue keys are external`() {
        assertTrue(isExternalQueueKey("archive:stnickspicks2024.flac16"))
        assertTrue(isExternalQueueKey(m3uQueueKey("https://example.com/a.m3u")))
        assertFalse(isExternalQueueKey("show:1997-11-22"))
        assertFalse(isExternalQueueKey("local-playlist:abc"))
        assertFalse(isExternalQueueKey(null))
    }
}
