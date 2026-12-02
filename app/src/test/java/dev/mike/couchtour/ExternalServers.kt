package dev.mike.couchtour

import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest

/**
 * Stands archive.org and an M3U host up on one local [MockWebServer]. The production client
 * only talks https to fixed hosts, so an interceptor rewrites every request to the local
 * server (keeping the path) instead of weakening that check for tests.
 */
class ExternalServers {
    private val server = MockWebServer()
    private val originalClient = externalHttpClient

    @Volatile var m3uBody: String = ""
    @Volatile var archiveBody: String = javaClass.classLoader!!
        .getResourceAsStream("fixtures/archive_stnickspicks2024_metadata.json")!!
        .bufferedReader().use { it.readText() }
    val m3uRequests = java.util.concurrent.atomic.AtomicInteger()

    fun start() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl?.encodedPath.orEmpty()
                return when {
                    path == "/metadata/$ARCHIVE_ID" -> MockResponse().setBody(archiveBody)
                    path == M3U_PATH -> { m3uRequests.incrementAndGet(); MockResponse().setBody(m3uBody) }
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }
        server.start()
        externalHttpClient = originalClient.newBuilder().addInterceptor { chain ->
            val req = chain.request()
            val local = req.url.newBuilder().scheme("http").host(server.hostName).port(server.port).build()
            chain.proceed(req.newBuilder().url(local).build())
        }.build()
    }

    fun shutdown() {
        externalHttpClient = originalClient
        server.shutdown()
    }

    companion object {
        const val ARCHIVE_ID = "stnickspicks2024.flac16"
        const val M3U_PATH = "/lists/christmas.m3u"
        const val M3U_URL = "https://example.com$M3U_PATH"
        val M3U_V1 = """
            #EXTM3U
            #EXTINF:120,Alpha Song
            https://example.com/a.mp3
            #EXTINF:130,Beta Song
            https://example.com/b.mp3
            http://example.com/insecure.mp3
        """.trimIndent()
        val M3U_V2 = """
            #EXTM3U
            #EXTINF:120,Alpha Song
            https://example.com/a.mp3
            #EXTINF:140,Gamma Song
            https://example.com/g.mp3
        """.trimIndent()
    }
}
