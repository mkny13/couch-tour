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
