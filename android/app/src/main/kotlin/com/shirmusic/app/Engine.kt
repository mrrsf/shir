package com.shirmusic.app

import android.annotation.SuppressLint
import android.net.Uri
import android.util.Base64
import android.webkit.*
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * The YouTube engine: the iPhone app's own shir.js in a hidden page. It believes it's on an iPhone, because [SHIM] gives it the
 * two message channels it knows ("shir" for messages, "net" for the network) and passes them to this class.
 * Only the page itself (www.youtube.com, main frame) can use them; frames from other sites inside it can't.
 */
@SuppressLint("StaticFieldLeak")
object Engine {
    private const val ORIGIN = "https://www.youtube.com"
    private const val SHIM = """(()=>{const P={};let n=0;const c=o=>shirN.postMessage(JSON.stringify(o));
shirN.onmessage=e=>{const m=JSON.parse(e.data),p=P[m.i];delete P[m.i];if(p)m.e?p[1](new Error(m.e)):p[0](m.r)};
window.webkit={messageHandlers:{shir:{postMessage:m=>c({k:'msg',m})},net:{postMessage:m=>new Promise((a,b)=>{const i=++n;P[i]=[a,b];c({k:'net',i,m})})}}};
window.shirCall=(i,f,a)=>{Promise.resolve().then(()=>shir[f](...a)).then(r=>c({k:'ret',i,r:r===undefined?null:r}),e=>c({k:'ret',i,e:String(e&&e.message||e)}))};})();0"""

    private var view: WebView? = null
    private var ready = CompletableDeferred<Unit>()
    val isReady get() = ready.isCompleted
    private var starts = 0; private var tries = 0; private var calls = 0
    private val waiting = HashMap<Int, CompletableDeferred<JsonElement>>()
    private lateinit var agent: String
    private lateinit var script: String

    fun start() {
        main.launch {
            script = withContext(Dispatchers.IO) { app.assets.open("shir.js").bufferedReader().readText() }
            open()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun open() {
        view?.destroy()
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) { Log.add("Android System WebView is too old: update it in the Play Store"); return }
        val w = WebView(app); view = w
        // The desktop page, with this phone's real Chrome version.
        val chrome = Regex("""Chrome/(\d+)""").find(WebSettings.getDefaultUserAgent(app))?.groupValues?.get(1) ?: "140"
        agent = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$chrome.0.0.0 Safari/537.36"
        w.settings.apply { javaScriptEnabled = true; domStorageEnabled = true; userAgentString = agent; allowFileAccess = false; allowContentAccess = false; mediaPlaybackRequiresUserGesture = true }
        w.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        WebViewCompat.addWebMessageListener(w, "shirN", setOf(ORIGIN)) { _, m, _, mainFrame, reply -> if (mainFrame) m.data?.let { got(it, reply) } }
        w.webViewClient = object : WebViewClient() {
            override fun onPageFinished(v: WebView, url: String?) { if (v === view) v.evaluateJavascript(SHIM) { v.evaluateJavascript(script) { v.evaluateJavascript("shir.init();0", null) } } }
            override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest) = true
            override fun onRenderProcessGone(v: WebView, d: RenderProcessGoneDetail): Boolean { if (v === view) restart("page was closed by Android"); return true }
        }
        val me = ++starts; val patience = minOf(60, 20 + tries * 15); tries++
        main.launch { delay(patience * 1000L); if (starts == me && !ready.isCompleted) restart("not ready after $patience s") }
        w.loadDataWithBaseURL("$ORIGIN/", "<!DOCTYPE html><html><head><meta charset=utf-8></head><body></body></html>", "text/html", "utf-8", null)
    }
    fun restart(why: String) {
        Log.add("engine restart: $why")
        if (ready.isCompleted) { ready = CompletableDeferred(); Audio.engineLost() }
        waiting.values.forEach { it.completeExceptionally(IOException("engine restarted")) }; waiting.clear()
        open()
    }
    /** The hidden page can be frozen after a long time away. */
    fun checkAlive() { if (ready.isCompleted) main.launch { val ok = CompletableDeferred<Boolean>(); view?.evaluateJavascript("typeof shir==='object'") { ok.complete(it == "true") }
        if (withTimeoutOrNull(3000) { ok.await() } != true) restart("no answer after coming back") } }

    suspend fun raw(fn: String, vararg args: Any?): JsonElement = withContext(Dispatchers.Main.immediate) {
        val a = JsonArray(args.map(::js)).toString()
        repeat(2) { n ->
            withTimeoutOrNull(60_000) { ready.await() } ?: throw IOException("YouTube can't be reached")
            val i = ++calls; val d = CompletableDeferred<JsonElement>(); waiting[i] = d
            view?.evaluateJavascript("shirCall($i,'$fn',$a);0", null)
            try { withTimeoutOrNull(if (fn == "lyrics") 70_000 else 25_000) { d.await() }?.let { return@withContext it } } catch (e: IOException) { if (n == 1 || e.message != "engine restarted") throw e } finally { waiting.remove(i) }
            if (n == 0) checkAlive()
        }
        throw IOException("no answer from YouTube")
    }
    suspend inline fun <reified T> call(fn: String, vararg args: Any?): T { val r = raw(fn, *args); return withContext(Dispatchers.Default) { try { json.decodeFromJsonElement<T>(r) } catch (e: IllegalArgumentException) { throw IOException("YouTube answered something unexpected", e) } } }
    /** Doesn't wait for an answer (audio comes in as messages). */
    fun tell(fn: String, vararg args: Any?) { main.launch { withTimeoutOrNull(60_000) { ready.await() }; view?.evaluateJavascript("shir.$fn(...${JsonArray(args.map(::js))});0", null) } }
    fun js(v: Any?): JsonElement = when (v) { null -> JsonNull; is JsonElement -> v; is String -> JsonPrimitive(v); is Number -> JsonPrimitive(v); is Boolean -> JsonPrimitive(v); is List<*> -> JsonArray(v.map(::js)); else -> error("unsupported") }

    // MARK: Messages from the page
    private fun got(text: String, reply: JavaScriptReplyProxy) {
        main.launch {
            val m = withContext(Dispatchers.Default) { Json.parseToJsonElement(text).jsonObject }
            when (m["k"].str) {
                "msg" -> message(m["m"].o ?: return@launch)
                "net" -> { val i = m["i"]!!.jsonPrimitive.int; val r = net(m["m"].o!!); reply.postMessage(withContext(Dispatchers.Default) { buildJsonObject { put("i", i); r.fold({ put("r", it) }, { put("e", it.message ?: "network") }) }.toString() }) }
                "ret" -> waiting.remove(m["i"]!!.jsonPrimitive.int)?.let { d -> m["e"].str?.let { d.completeExceptionally(IOException(it)) } ?: d.complete(m["r"] ?: JsonNull) }
            }
        }
    }
    private fun message(m: JsonObject) {
        val job = m["job"].str ?: ""; fun num(k: String) = m[k]?.jsonPrimitive?.doubleOrNull ?: 0.0
        when (m["type"].str) {
            "log" -> { val t = m["text"].str ?: ""; Log.add(t); if (t == "innertube ready") { tries = 0; ready.complete(Unit) } }
            "error" -> Log.add("ERROR " + m["text"].str)
            "direct" -> Audio.byEngineId(job)?.direct(m["url"].str ?: "", num("length").toLong())
            "start" -> Audio.byEngineId(job)?.started(num("length").toLong())
            "chunk" -> m["data"].str?.let { Audio.byEngineId(job)?.append(Base64.decode(it, Base64.DEFAULT)) }
            "done" -> Audio.byEngineId(job)?.complete()
            "failed" -> Audio.byEngineId(job)?.fail(m["text"].str ?: "failed")
        }
    }

    // MARK: The page's network (no cross-site limits, own cookies, nothing of the user's)
    private object Jar : CookieJar {
        private val all = ConcurrentHashMap<String, Cookie>()
        private val consent = Cookie.Builder().name("SOCS").value("CAI").domain("youtube.com").build()     // no European consent page
        override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) = cookies.forEach { all[it.domain + "|" + it.path + "|" + it.name] = it }
        override fun loadForRequest(url: HttpUrl) = all.values.filter { it.name != "SOCS" && it.expiresAt > now() && it.matches(url) } + listOf(consent).filter { it.matches(url) }
    }
    private var client = client()
    private fun client() = OkHttpClient.Builder().cookieJar(Jar).connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build()
    /** Connections go stale while the phone sleeps or changes network. */
    fun freshNetwork() { val old = client; client = client(); main.launch(Dispatchers.IO) { old.connectionPool.evictAll() } }
    private suspend fun net(m: JsonObject): Result<JsonObject> = withContext(Dispatchers.IO) {
        try {
            val url = m["url"].str!!.toHttpUrl(); require(url.isHttps)
            val method = m["method"].str ?: "GET"; val b = Request.Builder().url(url)
            var type: String? = null
            m["headers"].o?.forEach { (k, v) -> if (k.equals("content-type", true)) type = v.str; if (!k.equals("accept-encoding", true) && !k.equals("cookie", true)) b.header(k, v.str ?: "") }
            if (m["headers"].o?.keys?.none { it.equals("user-agent", true) } != false) b.header("User-Agent", agent)
            val body = m["body"].str?.let { Base64.decode(it, Base64.DEFAULT) }
            b.method(method, if (method == "GET" || method == "HEAD") null else (body ?: ByteArray(0)).toRequestBody(type?.toMediaTypeOrNull()))
            val r = b.build()
            val resp = try { Net.run(r, client) } catch (e: IOException) { freshNetwork(); Net.run(r, client) }
            resp.use { x ->
                val data = x.body?.bytes() ?: ByteArray(0)
                Result.success(buildJsonObject { put("status", x.code)
                    putJsonObject("headers") { x.headers.names().filter { !it.equals("set-cookie", true) && !it.equals("content-encoding", true) && !it.equals("content-length", true) }.forEach { put(it, x.header(it)) } }
                    put("body", Base64.encodeToString(data, Base64.NO_WRAP)) })
            }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { Result.failure(IOException(e.message ?: "network")) }
    }

    // MARK: What the screens ask for
    private val artists = HashMap<String, Pair<Long, ArtistPage>>(); private val albums = HashMap<String, Pair<Long, AlbumPage>>()
    fun knownArtist(id: String) = artists[id]?.takeIf { now() - it.first < 1_800_000 }?.second
    fun knownAlbum(id: String) = albums[id]?.takeIf { now() - it.first < 1_800_000 }?.second
    suspend fun search(q: String, type: String? = null): SearchResults = call("search", q, type)
    suspend fun artist(id: String): ArtistPage = knownArtist(id) ?: (if (Uploads.isArtist(id)) Uploads.artist(id) else credited(id, call<ArtistPage>("artist", id))).let(Uploads::adding).also { artists[id] = now() to it }
    suspend fun artistMore(id: String, p: ArtistPage): ArtistPage {
        if (Uploads.isArtist(id) || p.pendingVideos == null) return p
        val m = try { call<ArtistMore>("artistMore", id, p.name, json.encodeToJsonElement(p.pendingVideos), p.fullAlbums != true) } catch (e: IOException) { return p }
        return credited(id, p.copy(songs = (p.songs + m.songs).distinctBy { it.id }, videos = m.videos, pendingVideos = null, albums = m.albums?.takeIf { it.isNotEmpty() }?.let { (it + p.albums).distinctBy { a -> a.id } } ?: p.albums)).also { artists[id] = now() to it }
    }
    /** On a singer's own page YouTube leaves his name off his albums and videos; without it the filter hides them. */
    private fun credited(id: String, p: ArtistPage): ArtistPage { val me = listOf(ArtistRef(p.name, id)); fun t(l: List<Track>?) = l?.map { if (it.artists.isEmpty()) it.copy(artists = me) else it }
        return p.copy(albums = p.albums.map { if (it.artists.isEmpty()) it.copy(artists = me) else it }.sortedByDescending { it.year ?: "" }, songs = t(p.songs)!!, videos = t(p.videos), pendingVideos = t(p.pendingVideos)) }
    suspend fun album(id: String): AlbumPage = knownAlbum(id) ?: (if (Uploads.isAlbum(id)) Uploads.page(id) else call<AlbumPage>("album", id)).also { albums[id] = now() to it }
    /** The album a song is on; null if YouTube has none for it. */
    suspend fun albumOf(t: Track): String? = t.album?.id?.takeIf { it.startsWith("MPRE") } ?: if (Uploads.isSong(t.id)) null else raw("songAlbum", t.id).str?.takeIf { it.isNotEmpty() }
    suspend fun upNext(id: String): List<Track> = if (Uploads.isSong(id)) emptyList() else call("upNext", id)
    fun prepare(l: List<Track>) { val ids = l.take(4).map { it.id }.filter { !Audio.has(it) && !Uploads.isSong(it) }; if (ids.isNotEmpty()) tell("prepare", ids) }
    suspend fun lyrics(t: Track): List<LyricsResult> = call("lyrics", if (Uploads.isSong(t.id)) "" else t.id, t.title, t.artists.firstOrNull()?.name ?: "", t.duration)
}
