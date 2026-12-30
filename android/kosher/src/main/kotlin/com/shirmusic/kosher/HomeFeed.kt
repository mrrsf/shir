package com.shirmusic.kosher

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** Fills Home with kosher music from searches for well-known singers and themes, as on the iPhone. */
class HomeFeed(private val w: KosherWhitelist, private val settings: KosherSettings, private val search: suspend (String, Kind) -> Results) {
    enum class Kind { ARTIST, SONG, ALBUM, VIDEO }
    class Results(val artists: List<KosherArtist> = emptyList(), val songs: List<KosherSong> = emptyList(), val albums: List<KosherAlbum> = emptyList())
    @Serializable data class Tile(val artist: KosherArtist? = null, val song: KosherSong? = null, val album: KosherAlbum? = null) { val id get() = artist?.id ?: song?.id ?: album?.id ?: "" }
    @Serializable data class Shelf(val title: String, val items: List<Tile>)
    @Serializable data class Mix(val title: String, val songs: List<KosherSong>)
    @Serializable data class Content(val speedDial: List<Tile> = emptyList(), val quickPicks: List<KosherSong> = emptyList(), val sections: List<Shelf> = emptyList(),
        val latest: List<KosherAlbum> = emptyList(), val albums: List<KosherAlbum> = emptyList(), val topSongs: List<KosherSong> = emptyList(), val mixes: List<Mix> = emptyList())

    fun saved(): Content? = settings.get(CACHE)?.let { try { json.decodeFromString(Content.serializer(), it) } catch (_: Exception) { null } }
    fun due(now: Long) = now - (settings.get(AT)?.toLongOrNull() ?: 0) > 6 * 3_600_000L

    /** A search that fails on a patchy signal is asked once more, so no singer goes missing for it. */
    private suspend fun one(q: String, k: Kind): Results {
        for (wait in longArrayOf(0, 1200)) { delay(wait); try { return search(q, k) } catch (e: CancellationException) { throw e } catch (_: Exception) {} }
        return Results()
    }
    /**
     * [quick]: somebody is waiting for the page (a new phone), so six searches run at once. Otherwise one at a time, spaced out,
     * so it never competes with a song that's starting. [partly] gets a page once it has all the singers; the rest comes in under it.
     */
    suspend fun load(now: Long, quick: Boolean = false, partly: (Content) -> Unit = {}): Content? = coroutineScope {
        val gate = Semaphore(if (quick) 6 else 1)
        suspend fun ask(q: String, k: Kind) = gate.withPermit { if (!quick) delay(GAP); one(q, k) }
        val singers = featured.shuffled().take(8).map { n -> async {
            val a = async { ask(n, Kind.ARTIST) }; val s = async { ask(n, Kind.SONG) }
            Triple(n, a.await().artists.firstOrNull { w.allows(it) && KosherWhitelist.normalize(it.title) == KosherWhitelist.normalize(n) }, s.await().songs.filter(w::shows).distinctBy { it.id }.take(10)) } }
        val newest = featured.shuffled().take(5).map { n -> async { ask(n, Kind.ALBUM).albums.filter(w::shows).take(5) } }
        val themed = themes.map { (t, q) -> async { t to ask(q, Kind.SONG).songs.filter(w::shows).distinctBy { it.id } } }
        val seen = featured.shuffled().take(3).map { n -> async { ask(n, Kind.VIDEO).songs.filter(w::shows).take(4) } }
        val artists = singers.awaitAll(); val albums = newest.awaitAll().flatten()
        val enough = artists.count { it.third.isNotEmpty() } >= 5
        if (enough) assemble(artists, emptyList(), albums, emptyList(), seed = now)?.let(partly)
        val c = assemble(artists, themed.awaitAll(), albums, seen.awaitAll().flatten(), seed = now)
        // Two or three singers (no internet) isn't a Home page: it's not shown or kept, and Home offers to try again.
        if (c == null || !enough) return@coroutineScope null
        if (c.mixes.size >= 3) { settings.set(CACHE, json.encodeToString(Content.serializer(), c)); settings.set(AT, now.toString()) }
        c
    }

    companion object {
        private const val CACHE = "homeFeed2"; private const val AT = "homeFeed2At"; private const val GAP = 400L
        private val json = Json { ignoreUnknownKeys = true }
        val featured = listOf("Avraham Fried", "Yaakov Shwekey", "Mordechai Shapiro", "Benny Friedman", "Ishay Ribo", "Shulem Lemmer",
            "Motty Steinmetz", "Lipa Schmeltzer", "Baruch Levine", "Eitan Katz", "Shloime Gertner", "8th Day", "Simcha Leiner", "Beri Weber",
            "Shmueli Ungar", "Joey Newcomb", "Zusha", "Gad Elbaz", "Nissim Black", "Mordechai Ben David", "Dovid Gabay", "Uri Davidi", "Yoni Z",
            "Ari Hill", "Levy Falkowitz", "Akiva Turgeman", "Hanan Ben Ari", "Itzik Dadya", "Abie Rotenberg", "Yossi Green")
        val themes = listOf("Shabbos Table" to "shabbos zemiros", "Chassidic Classics" to "chassidic songs", "Kumzitz" to "kumzitz",
            "Simcha & Wedding Dance" to "jewish wedding dance", "Acapella" to "jewish acapella", "Classic Hits" to "classic jewish music", "Niggunim" to "niggun")

        /** The same song under another name: without "(Live)", "feat." or its other-language half. */
        fun songKey(s: KosherSong): String {
            var t = s.title.lowercase().replace(Regex("""\([^)]*\)|\[[^\]]*]"""), "")
            val i = t.indexOf(" - ")
            if (i >= 0) { val a = t.substring(0, i); t = if (a.any { it in '\u0590'..'\u05FF' }) t.substring(i + 3) else a }
            t = t.replace(Regex("""\b(feat|ft)\..*"""), "").filter { it.isLetterOrDigit() }
            return t + "|" + (s.artists.firstOrNull() ?: "").lowercase()
        }
        fun assemble(byArtist: List<Triple<String, KosherArtist?, List<KosherSong>>>, themed: List<Pair<String, List<KosherSong>>>,
                     rawAlbums: List<KosherAlbum>, rawVideos: List<KosherSong>, mix: Boolean = true, seed: Long = 0): Content? {
            // The same order each time for one load, so nothing moves when the rest comes in.
            fun <T> List<T>.sh() = if (mix) shuffled(kotlin.random.Random(seed)) else this
            val albums = rawAlbums.distinctBy { it.id }; val videos = rawVideos.distinctBy { it.id }.sh()
            val latest = albums.sortedByDescending { it.year?.toIntOrNull() ?: 0 }.take(16); val first = latest.take(8).map { it.id }.toSet()
            val artists = byArtist.mapNotNull { it.second }
            val songs = byArtist.filter { it.third.isNotEmpty() }.map { (it.second?.title ?: it.first) to it.third }
            if (artists.isEmpty() && songs.isEmpty()) return null
            val dial = (0 until maxOf(artists.size, songs.size)).flatMap { i -> listOfNotNull(artists.getOrNull(i)?.let { Tile(artist = it) }, songs.getOrNull(i)?.second?.firstOrNull()?.let { Tile(song = it) }) }
            val used = HashSet<String>()
            val mixes = themed.mapNotNull { (t, l) ->
                val mine = l.distinctBy(::songKey); val fresh = mine.filter { songKey(it) !in used }
                val list = (if (fresh.size >= 8) fresh else mine).take(20); used += list.map(::songKey)
                if (list.size >= 5) Mix(t, list) else null
            }
            val sections = ArrayList<Shelf>()
            if (artists.size >= 4) sections += Shelf("Featured artists", artists.map { Tile(artist = it) })
            if (videos.size >= 4) sections += Shelf("Featured videos", videos.take(16).map { Tile(song = it) })
            songs.take(4).forEach { (n, l) -> sections += Shelf("Popular from $n", l.map { Tile(song = it) }) }
            return Content(dial.distinctBy { it.id }.take(18), songs.flatMap { it.second.drop(1).take(3) }.sh().take(20), sections, latest,
                albums.filter { it.id !in first }.sh().take(16), songs.flatMap { it.second.take(2) }.distinctBy { it.id }.sh().take(20), mixes)
        }
    }
}
