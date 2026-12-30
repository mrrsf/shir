package com.shirmusic.app

import com.shirmusic.kosher.*
import kotlinx.serialization.Serializable
import java.util.UUID

// The same shapes the iPhone app uses: what's saved in the account is read by both.
@Serializable data class ArtistRef(val name: String, val id: String = "")
@Serializable data class AlbumRef(val id: String, val name: String)
@Serializable data class Track(val id: String, val title: String, val artists: List<ArtistRef> = emptyList(), val album: AlbumRef? = null, val thumb: String = "",
    val duration: Int = 0, val videoType: String? = null, val plays: String? = null) {
    val artistLine get() = artists.joinToString(", ") { it.name }
    val art get() = thumb.ifEmpty { "https://i.ytimg.com/vi/$id/mqdefault.jpg" }
    val kosher get() = KosherSong(id, title, artists.map { it.name }, artists.map { Uploads.filterId(it.id) }, videoType, thumb, album?.name)
}
@Serializable data class AlbumItem(val id: String, val title: String, val artists: List<ArtistRef> = emptyList(), val year: String? = null, val thumb: String = "", val kind: String? = null) {
    val artistLine get() = artists.joinToString(", ") { it.name }
    val kosher get() = KosherAlbum(id, title, artists.map { it.name }, artists.map { Uploads.filterId(it.id) }, year, thumb, kind)
}
@Serializable data class ArtistItem(val id: String, val name: String, val thumb: String = "")
@Serializable data class SearchResults(val songs: List<Track> = emptyList(), val albums: List<AlbumItem> = emptyList(), val artists: List<ArtistItem> = emptyList(), val texts: List<String> = emptyList())
@Serializable data class ArtistPage(val name: String, val thumb: String = "", val songs: List<Track> = emptyList(), val albums: List<AlbumItem> = emptyList(), val artists: List<ArtistItem> = emptyList(),
    val videos: List<Track>? = null, val pendingVideos: List<Track>? = null, val about: String? = null, val fullAlbums: Boolean? = null, val monthly: String? = null)
@Serializable data class ArtistMore(val songs: List<Track> = emptyList(), val videos: List<Track> = emptyList(), val albums: List<AlbumItem>? = null)
@Serializable data class AlbumPage(val title: String, val artists: List<ArtistRef> = emptyList(), val year: String = "", val thumb: String = "", val songs: List<Track> = emptyList(), val kind: String? = null)
@Serializable data class LyricsResult(val source: String, val synced: String? = null, val plain: String? = null)
@Serializable data class Playlist(val id: String = UUID.randomUUID().toString().uppercase(), val name: String, val tracks: List<Track> = emptyList(), val about: String? = null,
    val mix: Boolean? = null, val joins: Map<String, String>? = null, val weekly: Double? = null, val cover: Double? = null)
@Serializable data class RecentItem(val kind: String, val id: String, val title: String, val subtitle: String = "", val thumb: String = "", val track: Track? = null) {
    companion object {
        fun song(t: Track) = RecentItem("song", t.id, t.title, "Song • " + t.artistLine, t.art, t)
        fun artist(a: ArtistItem) = RecentItem("artist", a.id, a.name, "Artist", a.thumb)
        fun album(a: AlbumItem) = RecentItem("album", a.id, a.title, "Album • " + a.artistLine, a.thumb)
        fun query(q: String) = RecentItem("query", "q:" + q.lowercase(), q)
    }
}
@Serializable data class Snapshot(val liked: List<Track> = emptyList(), val playlists: List<Playlist> = emptyList(), val downloads: List<Track> = emptyList(),
    val recent: List<Track> = emptyList(), val followed: List<ArtistItem> = emptyList(), val searches: List<RecentItem> = emptyList())

fun KosherSong.track() = Track(id, title, artists.mapIndexed { i, n -> ArtistRef(n, artistIds.getOrElse(i) { "" }) }, null, thumbnail ?: "", 0, videoType)
fun KosherAlbum.item() = AlbumItem(id, title, artists.mapIndexed { i, n -> ArtistRef(n, artistIds.getOrElse(i) { "" }) }, year, thumbnail ?: "", kind)
fun KosherArtist.item() = ArtistItem(id, title, thumbnail ?: "")

private val video = Regex("""ytimg\.com/vi(?:_webp)?/([A-Za-z0-9_-]{11})""")
private val size = Regex("""=w\d+-h\d+""")
/** Bigger artwork from the small address YouTube gives. */
fun artUrl(s: String, px: Int = 544): String? {
    if (s.isEmpty()) return null
    video.find(s)?.let { return "https://i.ytimg.com/vi/${it.groupValues[1]}/${if (px > 240) "hq720" else "mqdefault"}.jpg" }
    val r = s.replace(size, "=w$px-h$px"); return if (r.startsWith("//")) "https:$r" else r
}
fun clock(sec: Int) = if (sec >= 3600) "%d:%02d:%02d".format(sec / 3600, sec / 60 % 60, sec % 60) else "%d:%02d".format(sec / 60, sec % 60)

/**
 * Two phones changed the library since they last agreed ([base]): keep what each added, drop what either removed.
 * Without it, the last phone to save would undo the other's changes.
 */
object Merge {
    fun <T> lists(base: List<T>, mine: List<T>, theirs: List<T>, both: (T, T, T?) -> T = { _, b, _ -> b }, id: (T) -> String): List<T> {
        if (theirs == base) return mine
        if (mine == base) return theirs
        val was = base.associateBy(id); val my = mine.associateBy(id); val their = theirs.map(id).toSet()
        val added = mine.filter { id(it) !in was && id(it) !in their }
        return added + theirs.filter { id(it) !in was || id(it) in my }.map { t -> my[id(t)]?.let { m -> if (m == t) t else both(m, t, was[id(t)]) } ?: t }
    }
    private fun list(m: Playlist, t: Playlist, b: Playlist?): Playlist = when {
        b == null || m == b -> t
        t == b -> m
        else -> (if (m.name != b.name) t.copy(name = m.name) else t).copy(tracks = lists(b.tracks, m.tracks, t.tracks) { it.id })
    }
    fun snapshots(b: Snapshot, m: Snapshot, t: Snapshot) = Snapshot(
        lists(b.liked, m.liked, t.liked) { it.id }, lists(b.playlists, m.playlists, t.playlists, ::list) { it.id }, lists(b.downloads, m.downloads, t.downloads) { it.id },
        lists(b.recent, m.recent, t.recent) { it.id }.take(50), lists(b.followed, m.followed, t.followed) { it.id }, lists(b.searches, m.searches, t.searches) { it.id }.take(20))
}

object Lrc {
    class Line(val t: Double, val text: String)
    private val stamp = Regex("""\[(\d+):(\d+(?:\.\d+)?)]"""); private val word = Regex("""<\d+:\d+(\.\d+)?>""")
    fun parse(s: String): List<Line> = s.split("\n").flatMap { l ->
        val m = stamp.findAll(l).toList(); if (m.isEmpty()) return@flatMap emptyList()
        val text = l.substring(m.last().range.last + 1).replace(word, "").trim()
        m.map { Line(it.groupValues[1].toDouble() * 60 + it.groupValues[2].toDouble(), text) }
    }.sortedBy { it.t }
}
