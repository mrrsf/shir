package com.shirmusic.app

import android.content.Intent
import android.os.Build
import androidx.compose.runtime.*
import androidx.core.content.FileProvider
import com.shirmusic.app.Fs.field
import com.shirmusic.kosher.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.time.Instant
import java.util.concurrent.TimeUnit

object Cloud {
    fun start() { Uploads.refresh(); Connect.start(); PlayLog.send() }
    fun stop() = Connect.stop()
}

/** The kosher filter, as the screens use it. */
object K {
    private suspend fun get(url: String) = Net.text(url)
    val filter = KosherWhitelist(Prefs, ::get)
    private val feed = HomeFeed(filter, Prefs) { q, k ->
        val r = Engine.search(q, k.name.lowercase())
        HomeFeed.Results(r.artists.map { KosherArtist(it.id, it.name, it.thumb) }, r.songs.map { it.kosher }, r.albums.map { it.kosher })
    }
    /** Goes up when the rules change, so open screens filter again. */
    var version by mutableIntStateOf(0); private set
    var home by mutableStateOf<HomeFeed.Content?>(null); private set
    private var waiting: HomeFeed.Content? = null
    var loadingHome by mutableStateOf(false); private set
    var female by mutableStateOf(false); private set
    private var names: KosherSearch.Index? = null; private var checked = 0L; private var asking = false

    fun ok(t: Track) = filter.shows(t.kosher)
    fun ok(a: AlbumItem) = filter.shows(a.kosher)
    fun ok(a: ArtistItem) = filter.allows(KosherArtist(Uploads.filterId(a.id), a.name))
    fun allowFemale(on: Boolean) { female = on; filter.femaleMusic = on; changed() }
    fun changed() { filter.rulesChanged(); names = null; version++; Hub.recheck() }
    fun suggest(q: String) = (names ?: KosherSearch.Index(filter).also { names = it }).suggest(q)

    fun start() {
        filter.enabled = true; female = filter.femaleMusic; home = feed.saved()
        main.launch {
            asking = true; checked = now()
            if (withContext(Dispatchers.IO) { filter.rules.refresh() }) changed()
            asking = false; if (Account.allowed) Hub.restore(); loadHome(false)
            if (withContext(Dispatchers.IO) { try { filter.refreshShop(now()) } catch (e: CancellationException) { throw e } catch (_: Exception) { false } }) changed()
        }
    }
    /** The admin's rules again, at most every 30 seconds: while searching, and when Shir is opened. */
    fun freshen() { if (asking || now() - checked < 30_000) return; asking = true; checked = now(); main.launch { try { if (withContext(Dispatchers.IO) { filter.rules.refresh() }) changed() } finally { asking = false } } }
    suspend fun loadHome(force: Boolean) {
        if (loadingHome || (!force && home != null && !feed.due(now()))) return
        loadingHome = true; val first = home == null
        try { feed.load(now(), first || force) { if (first) home = it }?.let { if (force || first) home = it else waiting = it } } finally { loadingHome = false }
    }
    /** A fresh page never swaps in under your finger, only when you come back to Home. */
    fun showWaiting() { waiting?.let { home = it; waiting = null } }
}

/** Music added on the Shir admin page, for songs YouTube Music doesn't have. */
object Uploads {
    @Serializable data class Song(val id: String, val title: String, val artists: List<ArtistRef> = emptyList(), val duration: Int = 0, val size: Long = 0)
    @Serializable data class Album(val id: String, val title: String, val artists: List<ArtistRef> = emptyList(), val year: String = "", val kind: String = "Album", val thumb: String = "", val songs: List<Song> = emptyList(), val addedAt: Double? = null,
        /** When it really came out, "2020-04-28" (looked up by Shir Admin). */ val date: String? = null) {
        /** When it's news: the day it came out if that's known, else the day it was added. An old album added today isn't new. */
        val newsAt: Double get() = date?.let { try { java.time.LocalDate.parse(it).toEpochDay() * 86_400_000.0 } catch (_: Exception) { null } } ?: addedAt ?: 0.0
        val item get() = AlbumItem(id, title, artists, year.ifEmpty { null }, thumb, kind)
        val tracks get() = songs.map { Track(it.id, it.title, it.artists, AlbumRef(id, title), thumb, it.duration, "song") }
    }
    fun isSong(id: String) = id.startsWith("shirup-"); fun isAlbum(id: String) = id.startsWith("MPREup-"); fun isArtist(id: String) = id.startsWith("shirup-a-")
    /** Shir's own IDs say nothing about who the singer is, so only the name counts. */
    fun filterId(id: String) = if (isArtist(id)) "" else id
    var list by mutableStateOf<List<Album>>(emptyList()); private set
    private var asked = 0L
    private val saved by lazy { File(app.filesDir, "uploads.json") }

    fun refresh() {
        if (list.isEmpty() && saved.exists()) try { list = json.decodeFromString(saved.readText()) } catch (_: Exception) {}
        if (now() - asked < 120_000 || !Account.open) return; asked = now()
        main.launch { try { load() } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("uploads: ${e.message}") } }
    }
    private suspend fun load() {
        val q = Json.parseToJsonElement("""{"structuredQuery":{"from":[{"collectionId":"uploads"}],"where":{"fieldFilter":{"field":{"fieldPath":"shared"},"op":"EQUAL","value":{"booleanValue":true}}}}}""")
        val (c, t) = Net.text(Fs.DOCS.dropLast(1) + ":runQuery", "POST", q, Account.token()); if (c != 200) return
        val new = withContext(Dispatchers.Default) { Json.parseToJsonElement(t).jsonArray.mapNotNull { r -> val d = r.o?.get("document").o ?: return@mapNotNull null
            val at = d.field("addedAt", "integerValue")?.toDoubleOrNull() ?: d.field("addedAt", "doubleValue")?.toDoubleOrNull()
            try { json.decodeFromString<Album>(d.field("json", "stringValue") ?: "").copy(addedAt = at).takeIf { it.songs.isNotEmpty() } } catch (_: Exception) { null } }.sortedByDescending { it.addedAt ?: 0.0 } }
        if (new != list) { list = new; withContext(Dispatchers.IO) { saved.writeText(json.encodeToString(new)) } }
    }
    val fresh get() = list.filter { it.newsAt > now() - 30 * 86_400_000.0 }.sortedByDescending { it.newsAt }.take(6).map { it.item }
    fun page(id: String): AlbumPage { val a = list.firstOrNull { it.id == id } ?: throw IOException("This isn't in Shir any more."); return AlbumPage(a.title, a.artists, a.year, a.thumb, a.tracks, a.kind) }
    fun artist(id: String): ArtistPage { val a = list.firstOrNull { x -> (x.artists + x.songs.flatMap { it.artists }).any { it.id == id } } ?: throw IOException("This isn't in Shir any more.")
        return ArtistPage((a.artists + a.songs.flatMap { it.artists }).first { it.id == id }.name, a.thumb) }
    /** A singer's page with what was added for him. */
    fun adding(p: ArtistPage): ArtistPage {
        val n = KosherWhitelist.normalize(p.name); fun his(l: List<ArtistRef>) = ' ' in n && l.any { KosherWhitelist.normalize(it.name) == n } || l.any { isArtist(it.id) && KosherWhitelist.normalize(it.name) == n }
        val a = list.filter { his(it.artists) }.map { it.item }; val s = list.flatMap { it.tracks }.filter { his(it.artists) }
        return p.copy(albums = (p.albums + a).distinctBy { it.id }.sortedByDescending { it.year ?: "" }, songs = (p.songs + s).distinctBy { it.id })
    }
    fun find(q: String): SearchResults {
        val w = KosherWhitelist.normalize(q).split(" ").filter { it.isNotEmpty() }; if (w.sumOf { it.length } < 2) return SearchResults()
        fun fits(t: String, l: List<ArtistRef>): Boolean { val h = KosherWhitelist.normalize(t + " " + l.joinToString(" ") { it.name }).split(" "); return w.all { x -> h.any { it.startsWith(x) } } }
        return SearchResults(list.flatMap { it.tracks }.filter { fits(it.title, it.artists) }.take(8), list.filter { it.songs.size > 1 && fits(it.title, it.artists) }.map { it.item }.take(6),
            list.flatMap { a -> a.artists.filter { isArtist(it.id) && fits("", listOf(it)) }.map { ArtistItem(it.id, it.name, a.thumb) } }.distinctBy { it.id })
    }
    suspend fun fetch(job: Audio.Job) = withContext(Dispatchers.IO) {
        try {
            if (list.isEmpty()) load()
            val s = list.flatMap { it.songs }.firstOrNull { it.id == job.id } ?: throw IOException("this song isn't in Shir any more")
            var at = 0L; job.started(s.size)
            while (at < s.size) {
                val to = minOf(s.size, at + if (at == 0L) 262_144 else 1_048_576) - 1; var got: ByteArray? = null
                for (w in longArrayOf(0, 500, 1000, 2000, 4000)) { delay(w)
                    try { Net.run(Request.Builder().url("https://firebasestorage.googleapis.com/v0/b/files.shir.invalid/o/uploads%2F${s.id}.m4a?alt=media").header("Authorization", "Firebase " + Account.token()).header("Range", "bytes=$at-$to").build()).use { if (it.code == 206) got = it.body!!.bytes() else if (it.code == 403 || it.code == 404) throw Trouble("refused ${it.code}") } } catch (e: IOException) {}
                    if (got != null) break }
                val d = got ?: throw IOException("the song couldn't be fetched"); if (d.isEmpty()) throw IOException("empty"); job.append(d); at += d.size
            }
            job.complete()
        } catch (e: CancellationException) { throw e } catch (e: Exception) { job.fail(e.message ?: "network") }
    }
}

/** Every song listened to for 30 seconds, saved to the account for the year-end Rewind (Settings says so). */
object PlayLog {
    private var key = ""; private var counted = ""; private var sending = false
    private var waiting: List<JsonObject> by object { var v: List<JsonObject>? = null
        operator fun getValue(a: Any?, b: Any?) = v ?: (Prefs.get("playLogPending")?.let { try { Json.parseToJsonElement(it).jsonArray.map { x -> x.jsonObject } } catch (_: Exception) { null } } ?: emptyList()).also { v = it }
        operator fun setValue(a: Any?, b: Any?, n: List<JsonObject>) { v = n; Prefs.set("playLogPending", JsonArray(n).toString()) } }
    fun newPlay(t: Track) { key = t.id + "@" + now() }
    fun tick(t: Track, time: Double, length: Double) {
        if (counted == key || !key.startsWith(t.id + "@") || time < if (length > 0) minOf(30.0, length / 2) else 30.0) return
        counted = key; val uid = Account.uid ?: return
        waiting = (waiting + buildJsonObject { put("uid", uid); put("fields", buildJsonObject {
            put("songId", Fs.s(t.id)); put("title", Fs.s(t.title)); put("artists", Fs.list(t.artists.map { Fs.s(it.name) })); put("artistIds", Fs.list(t.artists.map { Fs.s(it.id) }))
            put("album", Fs.s(t.album?.name ?: "")); put("albumId", Fs.s(t.album?.id ?: "")); put("art", Fs.s(t.art)); put("length", Fs.i(length.toLong())); put("video", Fs.b(false))
            putJsonObject("at") { put("timestampValue", Instant.ofEpochMilli(now()).toString()) }
            put("user", Fs.s(Account.name ?: "")); put("email", Fs.s(Account.email ?: "")); put("device", Fs.s(Prefs.installId)) }) }).takeLast(2000)
        send()
    }
    fun send() {
        if (sending || !Account.open) return; sending = true
        main.launch { try { while (true) {
            val uid = Account.uid ?: break; val e = waiting.firstOrNull { it["uid"].str == uid } ?: break
            val (c, _) = Net.text(Fs.DOCS + "users/$uid/plays", "POST", JsonObject(mapOf("fields" to e["fields"]!!)), Account.token())
            if (c >= 500 || c == 401 || c == 403 || c == 429) break
            waiting = waiting - e
        } } catch (e: CancellationException) { throw e } catch (_: Exception) {} finally { sending = false } }
    }
}

/** "Playing now" for the admin page, only while the admin has it switched on (Settings says when it is). */
object Activity {
    var on by mutableStateOf(false); private set
    private var last = 0L; private var recent = emptyList<JsonElement>()
    /** Test copies never show up as phones on the admin page. */
    suspend fun refreshSwitch() { if (BuildConfig.LAB || BuildConfig.DEBUG || Build.HARDWARE in setOf("ranchu", "goldfish")) return; try { val (c, j) = Net.obj(Fs.DOCS + "shir/rules?mask.fieldPaths=activity"); if (c != 200) return; val v = j["fields"].o?.get("activity").o?.get("booleanValue")?.jsonPrimitive?.booleanOrNull ?: false
        if (v && !on) { on = true; report() } else on = v } catch (e: CancellationException) { throw e } catch (_: Exception) {} }
    fun trackChanged(t: Track) { if (!on) return; recent = (listOf(Fs.map(mapOf("id" to Fs.s(t.id), "title" to Fs.s(t.title), "artist" to Fs.s(t.artistLine), "at" to Fs.i(now())))) + recent).take(50); report(true) }
    fun changed() { if (on && now() - last > 2000) report() }
    private fun report(withRecent: Boolean = false) {
        last = now(); val t = Hub.current
        val f = mutableMapOf("nowId" to Fs.s(t?.id ?: ""), "title" to Fs.s((t?.title ?: "").take(400)), "artist" to Fs.s(t?.artistLine ?: ""), "art" to Fs.s(t?.art ?: ""), "lengthMs" to Fs.i((Hub.duration * 1000).toLong()), "positionMs" to Fs.i((Hub.time * 1000).toLong()),
            "isPlaying" to Fs.b(Hub.playing), "updatedAt" to Fs.i(now()), "appVersion" to Fs.s("Android ${app.version}"), "model" to Fs.s("${phoneName()} · Android ${Build.VERSION.RELEASE}"), "user" to Fs.s((Account.name ?: "").take(100)), "email" to Fs.s((Account.email ?: "").take(200)))
        if (withRecent) f["recent"] = Fs.list(recent)
        main.launch { try { Net.text(Fs.DOCS + "activity/${Prefs.installId}?" + f.keys.joinToString("&") { "updateMask.fieldPaths=$it" }, "PATCH", buildJsonObject { put("fields", JsonObject(f)) }) } catch (_: IOException) {} }
    }
}

/** One song at a time per account, and "Playing on …": the same live connection as on the iPhone. */
object Connect {
    private const val DB = "https://live.shir.invalid"
    @Serializable data class State(val queue: List<Track> = emptyList(), val index: Int = 0, val time: Double = 0.0, val at: Double = 0.0, val isPlaying: Boolean = false, val duration: Double = 0.0, val shuffle: Boolean? = null, val again: Int? = null) {
        val current get() = queue.getOrNull(index)
        val live get() = if (isPlaying) minOf(if (duration > 0) duration else Double.MAX_VALUE, time + (now() - at) / 1000) else time }
    @Serializable data class Device(val id: String = "", val name: String = "", val model: String = "", val lastSeen: Double = 0.0, val state: State? = null) { val online get() = now() - lastSeen < 90_000 }
    @Serializable data class Command(val cmd: String, val at: Double, val from: String, val state: State? = null, val time: Double? = null)
    var devices by mutableStateOf<List<Device>>(emptyList()); private set
    /** The other device that's playing, when this one isn't. */
    val remote get() = if (Hub.playing) null else devices.filter { it.online && it.state?.isPlaying == true }.maxByOrNull { it.lastSeen }
    private var stream: Job? = null; private var beat: Job? = null; private var soon: Job? = null
    private var tree = JsonObject(emptyMap()); private var was = false; private var claimed = 0L; private val told = HashSet<String>()

    fun start() { if (!Account.open) return
        if (stream?.isActive != true) stream = main.launch { listen() }
        if (beat?.isActive != true) beat = main.launch { while (true) { report(); delay(30_000) } } }
    fun rest() { stream?.cancel(); beat?.cancel(); main.launch { report() } }
    fun stop() { stream?.cancel(); beat?.cancel(); devices = emptyList(); tree = JsonObject(emptyMap()) }
    fun changed() {
        if (Hub.playing && !was) { claimed = now(); told.clear(); start(); claim() }
        was = Hub.playing; soon?.cancel(); soon = main.launch { delay(400); report() }
    }
    private fun claim() { if (Hub.playing && now() - claimed < 6000) devices.filter { it.online && it.state?.isPlaying == true && it.id !in told && it.state.at < claimed + 500 }.forEach { told += it.id; send("pause", it.id) } }
    private fun mine(): State? { if (Hub.current == null) return null; val lo = maxOf(0, Hub.index - 5); return State(Hub.queue.subList(lo, minOf(Hub.queue.size, Hub.index + 50)).toList(), Hub.index - lo, Hub.time, now().toDouble(), Hub.playing, Hub.duration, Hub.shuffle, Hub.repeat) }
    private suspend fun put(path: String, v: JsonElement) { try { Net.text("$DB/$path.json?auth=${Account.token()}", "PUT", v) } catch (e: CancellationException) { throw e } catch (_: Exception) {} }
    private suspend fun report() { val u = Account.uid ?: return; if (Account.open) put("users/$u/devices/${Prefs.deviceId}", json.encodeToJsonElement(Device(Prefs.deviceId, phoneName(), "Android", now().toDouble(), mine()))) }
    fun send(cmd: String, to: String, s: State? = null, time: Double? = null) { val u = Account.uid ?: return; main.launch { put("users/$u/commands/$to", json.encodeToJsonElement(Command(cmd, now().toDouble(), Prefs.deviceId, s, time))) }
        devices = devices.map { d -> if (d.id == to && d.state != null) d.copy(state = when (cmd) { "pause" -> d.state.copy(time = d.state.live, isPlaying = false); "resume" -> d.state.copy(at = now().toDouble(), isPlaying = true); else -> d.state }) else d } }
    fun playHere(d: Device) { val s = d.state ?: return; send("pause", d.id); Hub.play(s.queue, s.index, s.live) }
    fun playThere(d: Device) { val s = mine() ?: return; send("take", d.id, s.copy(isPlaying = true)); Hub.pause() }
    private fun handle(c: Command) {
        if (c.at <= Prefs.long("connectLastCmd") || c.from == Prefs.deviceId || now() - c.at > 120_000) return
        Prefs.long("connectLastCmd", c.at.toLong())
        when (c.cmd) {
            "take" -> c.state?.let { Hub.setShuffled(it.shuffle == true); Hub.play(it.queue, it.index, it.live, it.isPlaying) }
            "pause" -> Hub.pause(); "resume" -> Hub.resume(); "next" -> Hub.next(); "previous" -> Hub.previous(); "seek" -> c.time?.let(Hub::seek)
            "shuffle" -> Hub.setShuffled(c.time == 1.0); "repeat" -> Hub.setAgain((c.time ?: 0.0).toInt().coerceIn(0, 2))
            "queue" -> c.state?.let { s -> val i = s.queue.indexOfFirst { it.id == Hub.current?.id }; if (i >= 0) { Hub.clearQueue(); Hub.addToQueue(s.queue.drop(i + 1)) } }
        }
    }
    private val long by lazy { Net.client.newBuilder().readTimeout(75, TimeUnit.SECONDS).build() }       // the server says something every 30 s
    private suspend fun listen() {
        var wait = 1000L
        while (true) {
            val u = Account.uid ?: return
            try {
                Net.run(Request.Builder().url("$DB/users/$u.json?auth=${Account.token()}").header("Accept", "text/event-stream").build(), long).use { r ->
                    if (r.code != 200) throw IOException("HTTP ${r.code}"); wait = 1000
                    coroutineScope { val closer = launch { try { awaitCancellation() } finally { withContext(NonCancellable + Dispatchers.IO) { r.close() } } }
                        withContext(Dispatchers.IO) { val s = r.body!!.source(); var event = ""
                            while (true) { val l = s.readUtf8Line() ?: break
                                if (l.startsWith("event:")) event = l.drop(6).trim()
                                else if (l.startsWith("data:")) { if (event == "auth_revoked" || event == "cancel") break; if (event == "put" || event == "patch") { val o = Json.parseToJsonElement(l.drop(5).trim()).jsonObject; withContext(Dispatchers.Main) { got(event, o) } } } } }
                        closer.cancel() }
                }
            } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            delay(wait); wait = minOf(wait * 2, 30_000)
        }
    }
    private fun JsonObject.setting(p: List<String>, v: JsonElement?): JsonObject = when { p.isEmpty() -> v.o ?: JsonObject(emptyMap()); p.size == 1 -> JsonObject(if (v == null || v is JsonNull) this - p[0] else this + (p[0] to v)); else -> JsonObject(this + (p[0] to (this[p[0]].o ?: JsonObject(emptyMap())).setting(p.drop(1), v))) }
    private fun got(event: String, o: JsonObject) {
        val p = (o["path"].str ?: return).split("/").filter { it.isNotEmpty() }
        if (event == "put") tree = tree.setting(p, o["data"]) else o["data"].o?.forEach { (k, v) -> tree = tree.setting(p + k.split("/"), v) }
        devices = tree["devices"].o.orEmpty().filterKeys { it != Prefs.deviceId }.mapNotNull { (k, v) -> try { json.decodeFromJsonElement<Device>(v).copy(id = k) } catch (_: Exception) { null } }.sortedBy { it.name }
        claim()
        if (p.isEmpty() || p[0] == "commands") tree["commands"].o?.get(Prefs.deviceId)?.let { try { handle(json.decodeFromJsonElement(it)) } catch (_: Exception) {} }
    }
}

/** New versions, from Shir's GitHub page. Android itself refuses one that isn't signed with Shir's key. */
object Updater {
    private const val INFO = "https://github.com/mrrsf/shir/releases/download/android/shir-android.json"
    @Serializable data class Info(val version: String, val code: Int, val url: String, val notes: String = "", val sha256: String = "")
    var new by mutableStateOf<Info?>(null); private set
    /** Has to be installed before Shir can be used (the admin's switch). */
    var must by mutableStateOf(false); private set
    var progress by mutableStateOf<Float?>(null); private set
    var trouble by mutableStateOf<String?>(null); private set
    fun check() { if (BuildConfig.LAB || BuildConfig.DEBUG) return
        main.launch { try {
            val (c, t) = Net.text("$INFO?t=${now()}"); if (c != 200) return@launch; val i = json.decodeFromString<Info>(t)
            new = i.takeIf { it.code > BuildConfig.VERSION_CODE }
            must = new != null && listOf("shir/rules", "commands/update-${Prefs.installId}").any { p -> val (_, j) = Net.obj(Fs.DOCS + p + "?mask.fieldPaths=requireNewest"); j["fields"].o?.get("requireNewest").o?.get("booleanValue")?.jsonPrimitive?.booleanOrNull == true }
        } catch (e: CancellationException) { throw e } catch (_: Exception) {} } }
    fun install() { val i = new ?: return; if (progress != null) return; progress = 0f; trouble = null
        main.launch { try {
            val f = File(app.cacheDir, "update/Shir.apk")
            withContext(Dispatchers.IO) { f.parentFile!!.mkdirs()
                Net.run(Request.Builder().url(i.url).build()).use { r -> if (!r.isSuccessful) throw IOException("HTTP ${r.code}"); val n = r.body!!.contentLength(); var got = 0L; val md = java.security.MessageDigest.getInstance("SHA-256")
                    r.body!!.byteStream().use { s -> f.outputStream().use { o -> val b = ByteArray(65536); while (true) { val k = s.read(b); if (k < 0) break; o.write(b, 0, k); md.update(b, 0, k); got += k; if (n > 0) withContext(Dispatchers.Main) { progress = got.toFloat() / n } } } }
                    if (i.sha256.isNotEmpty() && md.digest().joinToString("") { "%02x".format(it) } != i.sha256) throw IOException("the file didn't arrive whole") } }
            Hub.save()
            app.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(FileProvider.getUriForFile(app, app.packageName + ".files", f), "application/vnd.android.package-archive").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION))
        } catch (e: CancellationException) { throw e } catch (e: Exception) { trouble = "The update couldn't be downloaded. Try again."; Log.add("update: ${e.message}") } finally { progress = null } } }
}
