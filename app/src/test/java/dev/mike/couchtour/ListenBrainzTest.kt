package dev.mike.couchtour

import java.io.File
import java.net.URL
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ListenBrainzTest {
    @get:Rule val tmp = TemporaryFolder()
    private lateinit var server: MockWebServer
    private lateinit var client: ListenBrainzClient

    @Before fun setUp() {
        server = MockWebServer().also { it.start() }
        client = ListenBrainzClient(server.url("/").toString().trimEnd('/'))
    }
    @After fun tearDown() { server.shutdown() }

    private fun info(id: String = "t1", durationMs: Long? = 300_000) = ListenTrackInfo(
        id = id, artistName = "Phish", trackName = "Tweezer", showDate = "1997-11-22",
        venue = "Hampton Coliseum", source = "phish.in", durationMs = durationMs, trackNumber = 3,
        musicServiceName = "phish.in", clientVersion = "1.2.3",
    )

    private fun listen(id: String = "t1|100", at: Long = 100) = PendingListen(
        id, at, "Phish", "Tweezer", "1997-11-22 Hampton Coliseum", "phish.in",
        "1997-11-22", 300_000, 3, "phish.in", "1.2.3",
    )

    private fun queue() = ListenQueue(File(tmp.root, "q.json"))

    /** Ticks once a second for [seconds] seconds starting at t=0; returns emitted listens. */
    private fun play(t: ListenTracker, seconds: Int) =
        (0..seconds).mapNotNull { t.onTick(true, it * 1000L) }

    @Test fun `29 seconds does not count`() {
        val t = ListenTracker().apply { onTrackStarted(info(), 100) }
        assertTrue(play(t, 29).isEmpty())
    }

    @Test fun `30 seconds counts once`() {
        val t = ListenTracker().apply { onTrackStarted(info(), 100) }
        val out = play(t, 90)
        assertEquals(1, out.size)
        assertEquals("t1|100", out[0].id)
        assertEquals("1997-11-22 Hampton Coliseum", out[0].releaseName)
    }

    @Test fun `seek forward without play time does not count`() {
        val t = ListenTracker().apply { onTrackStarted(info(), 100) }
        assertNull(t.onTick(true, 0))
        assertNull(t.onTick(true, 1000))
        // A seek moves the playhead, not the elapsed clock; only 3 s of real play happened.
        assertNull(t.onTick(true, 2000))
        assertNull(t.onTick(true, 3000))
    }

    @Test fun `pause does not accumulate`() {
        val t = ListenTracker().apply { onTrackStarted(info(), 100) }
        play(t, 20)
        assertNull(t.onTick(false, 21_000))
        assertNull(t.onTick(false, 200_000))
        assertNull(t.onTick(true, 201_000)) // resume tick: no credit for the paused gap
        assertNull(t.onTick(true, 205_000)) // 20 + 4 s
        assertNotNull(t.onTick(true, 212_000)) // 31 s
    }

    @Test fun `20 second track never counts`() {
        val t = ListenTracker().apply { onTrackStarted(info(durationMs = 20_000), 100) }
        assertTrue(play(t, 60).isEmpty())
    }

    @Test fun `repeat play counts again`() {
        val t = ListenTracker().apply { onTrackStarted(info(), 100) }
        assertEquals(1, play(t, 40).size)
        t.onTrackStarted(info(), 500)
        val again = play(t, 40)
        assertEquals("t1|500", again.single().id)
    }

    @Test fun `payload golden`() {
        val expected = """{"listen_type":"single","payload":[{"listened_at":100,"track_metadata":{"artist_name":"Phish","track_name":"Tweezer","release_name":"1997-11-22 Hampton Coliseum","additional_info":{"submission_client":"Couch Tour","submission_client_version":"1.2.3","music_service_name":"phish.in","source":"phish.in","show_date":"1997-11-22","duration_ms":300000,"tracknumber":3}}}]}"""
        assertEquals(expected, buildSubmitPayload(listOf(listen()), "single"))
    }

    @Test fun `release name is just the date without a venue`() {
        val t = ListenTracker().apply { onTrackStarted(info().copy(venue = null), 100) }
        assertEquals("1997-11-22", play(t, 31).single().releaseName)
    }

    @Test fun `enqueue twice gives one entry`() {
        val q = queue()
        assertTrue(q.enqueue(listen()))
        assertFalse(q.enqueue(listen()))
        assertEquals(1, q.size())
    }

    @Test fun `queue survives reopening the file`() {
        queue().apply { enqueue(listen("a|1", 1)); enqueue(listen("b|2", 2)) }
        val reopened = queue()
        assertEquals(listOf("a|1", "b|2"), reopened.peekBatch(10).map { it.id })
        assertFalse(reopened.enqueue(listen("a|1", 1)))
    }

    @Test fun `queue caps at 5000 dropping oldest`() {
        val q = queue()
        for (i in 0 until LISTEN_QUEUE_CAP + 3) q.enqueue(listen("x|$i", i.toLong()))
        assertEquals(LISTEN_QUEUE_CAP, q.size())
        assertEquals("x|3", q.peekBatch(1).single().id)
    }

    @Test fun `200 removes the entry and sends token header`() {
        val q = queue().apply { enqueue(listen()) }
        server.enqueue(MockResponse().setResponseCode(200).setBody("{\"status\":\"ok\"}"))
        val out = drainOnce(q, client, "secret-token")
        assertEquals(1, out.submitted)
        assertEquals(0, q.size())
        val req = server.takeRequest()
        assertEquals("/1/submit-listens", req.path)
        assertEquals("Token secret-token", req.getHeader("Authorization"))
        assertEquals("single", Json.parseToJsonElement(req.body.readUtf8()).jsonObject["listen_type"]!!.jsonPrimitive.content)
    }

    @Test fun `several entries go as one import`() {
        val q = queue().apply { enqueue(listen("a|1", 1)); enqueue(listen("b|2", 2)) }
        server.enqueue(MockResponse().setResponseCode(200))
        drainOnce(q, client, "t")
        val body = Json.parseToJsonElement(server.takeRequest().body.readUtf8()).jsonObject
        assertEquals("import", body["listen_type"]!!.jsonPrimitive.content)
        assertEquals(2, body["payload"]!!.jsonArray.size)
        assertEquals(0, q.size())
    }

    @Test fun `503 keeps entry and backoff doubles to the cap`() {
        val q = queue().apply { enqueue(listen()) }
        var delay = 0L
        val seen = mutableListOf<Long>()
        repeat(9) {
            server.enqueue(MockResponse().setResponseCode(503))
            delay = drainOnce(q, client, "t", delay).nextDelayMs
            seen += delay
        }
        assertEquals(
            listOf(30_000L, 60_000L, 120_000L, 240_000L, 480_000L, 960_000L, 1_920_000L, 3_600_000L, 3_600_000L),
            seen,
        )
        assertEquals(1, q.size())
    }

    @Test fun `network error keeps entry and backs off`() {
        val q = queue().apply { enqueue(listen()) }
        server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START))
        val out = drainOnce(q, client, "t")
        assertEquals(30_000L, out.nextDelayMs)
        assertEquals(1, q.size())
    }

    @Test fun `429 honours Retry-After`() {
        val q = queue().apply { enqueue(listen()) }
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "120"))
        val out = drainOnce(q, client, "t")
        assertEquals(120_000L, out.nextDelayMs)
        assertEquals(1, q.size())
    }

    @Test fun `401 reports unauthorized and keeps entries`() {
        val q = queue().apply { enqueue(listen()) }
        server.enqueue(MockResponse().setResponseCode(401))
        val out = drainOnce(q, client, "t")
        assertTrue(out.tokenInvalid)
        assertEquals(1, q.size())
    }

    @Test fun `400 drops the entry and logs without the token`() {
        val q = queue().apply { enqueue(listen()) }
        server.enqueue(MockResponse().setResponseCode(400))
        val lines = mutableListOf<String>()
        val out = drainOnce(q, client, "secret-token", log = { lines += it })
        assertEquals(0, q.size())
        assertEquals(0L, out.nextDelayMs)
        assertEquals(1, lines.size)
        assertFalse(lines[0].contains("secret-token"))
    }

    @Test fun `bad entry in an import batch only drops itself`() {
        val q = queue().apply { enqueue(listen("a|1", 1)); enqueue(listen("b|2", 2)) }
        server.enqueue(MockResponse().setResponseCode(400)) // whole batch
        server.enqueue(MockResponse().setResponseCode(200)) // a
        server.enqueue(MockResponse().setResponseCode(400)) // b
        val out = drainOnce(q, client, "t")
        assertEquals(1, out.submitted)
        assertEquals(0, q.size())
    }

    @Test fun `validate-token valid`() {
        server.enqueue(MockResponse().setBody("""{"code":200,"message":"Token valid.","valid":true,"user_name":"mike"}"""))
        assertEquals(TokenCheck.Valid("mike"), client.validateToken("t"))
        assertEquals("/1/validate-token", server.takeRequest().path)
    }

    @Test fun `validate-token invalid`() {
        server.enqueue(MockResponse().setBody("""{"code":200,"message":"Token invalid.","valid":false}"""))
        assertEquals(TokenCheck.Invalid, client.validateToken("bad"))
        server.enqueue(MockResponse().setResponseCode(401).setBody("""{"code":401,"error":"Invalid authorization token."}"""))
        assertEquals(TokenCheck.Invalid, client.validateToken("bad"))
    }
}
