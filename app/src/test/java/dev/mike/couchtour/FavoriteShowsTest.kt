package dev.mike.couchtour

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class FavoriteShowsTest {

    private val context: Context get() = ApplicationProvider.getApplicationContext()

    @Before
    fun setUp() {
        context.getSharedPreferences("favorite_shows", Context.MODE_PRIVATE).edit().clear().commit()
        context.getSharedPreferences("saved_shows", Context.MODE_PRIVATE).edit().clear().commit()
        FavoriteShows.init(context)
    }

    private fun billy() = FavoriteShowRecord.of("billy-strings", "Billy Strings", "2026-11-21", "Ryman", "Nashville, TN")

    @Test
    fun `toggle favorites and unfavorites a show`() {
        FavoriteShows.toggle(billy())
        assertTrue(FavoriteShows.contains("billy-strings/2026-11-21"))
        assertEquals(setOf("billy-strings/2026-11-21"), FavoriteShows.keys.value)
        assertEquals("Ryman", FavoriteShows.active().single().venue)

        FavoriteShows.toggle(billy())
        assertFalse(FavoriteShows.contains("billy-strings/2026-11-21"))
        assertEquals(emptySet<String>(), FavoriteShows.keys.value)
        assertTrue(FavoriteShows.active().isEmpty())
    }

    @Test
    fun `favorites survive re-init`() {
        FavoriteShows.toggle(billy())
        FavoriteShows.init(context)
        assertTrue(FavoriteShows.contains("billy-strings/2026-11-21"))
        assertEquals("Nashville, TN", FavoriteShows.active().single().location)
    }

    @Test
    fun `same date for two artists never collides`() {
        FavoriteShows.toggle(billy())
        assertFalse(FavoriteShows.contains("phish/2026-11-21"))
        FavoriteShows.toggle(FavoriteShowRecord.of("phish", "Phish", "2026-11-21"))
        assertEquals(setOf("billy-strings/2026-11-21", "phish/2026-11-21"), FavoriteShows.keys.value)
        FavoriteShows.toggle(FavoriteShowRecord.of("phish", "Phish", "2026-11-21"))
        assertTrue(FavoriteShows.contains("billy-strings/2026-11-21"))
        assertFalse(FavoriteShows.contains("phish/2026-11-21"))
    }

    @Test
    fun `legacy bookmark dates migrate to phish once`() {
        context.getSharedPreferences("favorite_shows", Context.MODE_PRIVATE).edit().clear().commit()
        context.getSharedPreferences("saved_shows", Context.MODE_PRIVATE).edit()
            .putStringSet("show_keys", setOf("1997-11-17", "show:1998-01-02", "garbage")).commit()
        FavoriteShows.init(context)
        assertEquals(setOf("phish/1997-11-17", "phish/1998-01-02"), FavoriteShows.keys.value)
        assertEquals("Phish", FavoriteShows.active().first().artistName)
        assertNull(context.getSharedPreferences("saved_shows", Context.MODE_PRIVATE).getStringSet("show_keys", null))

        // Unfavoriting a migrated row sticks: a later init must not resurrect it.
        FavoriteShows.toggle(FavoriteShowRecord.of("phish", "Phish", "1997-11-17"))
        context.getSharedPreferences("saved_shows", Context.MODE_PRIVATE).edit()
            .putStringSet("show_keys", setOf("1997-11-17")).commit()
        FavoriteShows.init(context)
        assertFalse(FavoriteShows.contains("phish/1997-11-17"))
    }

    @Test
    fun `applyFromSync is last-writer-wins and honours tombstones`() {
        FavoriteShows.toggle(billy())
        val local = FavoriteShows.active().single()

        val older = local.copy(updatedAt = local.updatedAt - 10, deletedAt = local.updatedAt - 10)
        assertEquals(0, FavoriteShows.applyFromSync(listOf(older)))
        assertTrue(FavoriteShows.contains(local.showKey))

        val tombstone = local.copy(updatedAt = local.updatedAt + 5, deletedAt = local.updatedAt + 5)
        assertEquals(1, FavoriteShows.applyFromSync(listOf(tombstone)))
        assertFalse(FavoriteShows.contains(local.showKey))
        assertNotNull(FavoriteShows.changedSince(0).single().deletedAt)

        val remote = FavoriteShowRecord.of("moe", "moe.", "2026-01-01").copy(updatedAt = 99)
        FavoriteShows.applyFromSync(listOf(remote))
        assertTrue(FavoriteShows.contains("moe/2026-01-01"))
    }

    @Test
    fun `changedSince returns only rows past the watermark`() {
        FavoriteShows.toggle(billy())
        val at = FavoriteShows.changedSince(0).single().updatedAt
        assertTrue(FavoriteShows.changedSince(at).isEmpty())
    }

    @Test
    fun `migration stamps distinct updatedAt so sync batches can split`() {
        context.getSharedPreferences("favorite_shows", Context.MODE_PRIVATE).edit().clear().commit()
        val dates = (0 until 501).map { "%04d-%02d-01".format(1901 + it % 199, 1 + it / 199) }
        context.getSharedPreferences("saved_shows", Context.MODE_PRIVATE).edit()
            .putStringSet("show_keys", dates.toSet()).commit()
        FavoriteShows.init(context)
        val stamps = FavoriteShows.changedSince(0).map { it.updatedAt }
        assertEquals(501, stamps.size)
        assertEquals(501, stamps.toSet().size)
        assertTrue(stamps.all { it >= 1L })
    }
}
