package com.shirmusic.app

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import java.io.File

/** Liked songs, playlists, downloads and what was played, for whoever is signed in. Each account has its own files. */
object Library {
    var liked by mutableStateOf<List<Track>>(emptyList()); private set
    var playlists by mutableStateOf<List<Playlist>>(emptyList()); private set
    var downloads by mutableStateOf<List<Track>>(emptyList()); private set
    var recent by mutableStateOf<List<Track>>(emptyList()); private set
    var followed by mutableStateOf<List<ArtistItem>>(emptyList()); private set
    var searches by mutableStateOf<List<RecentItem>>(emptyList()); private set
    private var who = "nobody"
    private fun file(kind: String) = File(app.filesDir, "$kind-$who.json")
    private fun read(kind: String): Snapshot? = try { file(kind).takeIf { it.exists() }?.let { json.decodeFromString<Snapshot>(it.readText()) } } catch (_: Exception) { null }
    private var writer: Job? = null

    fun load() { Audio.load(); who = Prefs.get("acctUid") ?: "nobody"; set(read("library") ?: Snapshot()) }
    fun open(uid: String?) { flush(); who = uid ?: "nobody"; set(read("library") ?: Snapshot()) }
    private fun set(s: Snapshot) { liked = s.liked; playlists = s.playlists; downloads = s.downloads; recent = s.recent; followed = s.followed; searches = s.searches }
    fun snapshot() = Snapshot(liked, playlists, downloads, recent, followed, searches)
    /** What this phone and the account last agreed on; null before the first time. */
    fun base(): Snapshot? = read("base")
    fun settled(s: Snapshot) { write(file("base"), s) }
    private fun write(f: File, s: Snapshot) { val t = File(f.path + ".new"); t.writeText(json.encodeToString(Snapshot.serializer(), s)); t.renameTo(f) }
    private fun flush() { if (writer?.isActive == true) { writer?.cancel(); write(file("library"), snapshot()) }; writer = null }
    private fun save(changed: Boolean = true) {
        writer?.cancel(); val f = file("library")
        writer = main.launch { delay(250); val s = snapshot(); withContext(Dispatchers.IO) { write(f, s) } }
        if (changed) Account.libraryChanged()
    }
    fun apply(s: Snapshot) {
        // Taken out of Downloaded on another phone: its file goes here too.
        val left = s.downloads.map { it.id }.toSet(); downloads.filter { it.id !in left }.forEach { Audio.delete(it.id) }
        set(s); save(false); fetchMissing()
    }
    /** Songs downloaded on another phone come here on Wi-Fi; the arrow shows once they're here. */
    fun fetchMissing() { if (!app.onWifi) return; main.launch { downloads.filter { !Audio.has(it.id) && K.ok(it) }.take(30).forEach { t -> withContext(Dispatchers.IO) { try { Audio.job(t.id).awaitLength() } catch (_: Exception) {} }; delay(500) } } }

    fun isLiked(id: String) = liked.any { it.id == id }
    fun toggleLike(t: Track) { liked = if (isLiked(t.id)) liked.filter { it.id != t.id } else listOf(t) + liked; save() }
    fun like(l: List<Track>, on: Boolean) { val ids = l.map { it.id }.toSet(); liked = if (on) l.filter { !isLiked(it.id) } + liked else liked.filter { it.id !in ids }; save() }
    fun follows(id: String) = followed.any { it.id == id }
    fun toggleFollow(a: ArtistItem) { followed = if (follows(a.id)) followed.filter { it.id != a.id } else listOf(a) + followed; save() }
    fun played(t: Track) { recent = (listOf(t) + recent.filter { it.id != t.id }).take(50); save() }
    fun searched(r: RecentItem) { searches = (listOf(r) + searches.filter { it.id != r.id }).take(20); save() }
    fun forget(r: RecentItem?) { searches = if (r == null) emptyList() else searches.filter { it.id != r.id }; save() }

    fun isDownloaded(id: String) = Audio.has(id) && downloads.any { it.id == id }
    fun download(l: List<Track>) { val new = l.filter { t -> downloads.none { it.id == t.id } }; if (new.isNotEmpty()) { downloads = new + downloads; save() }; l.filter { !Audio.has(it.id) }.forEach { Audio.job(it.id) } }
    fun removeDownloads(l: List<Track>) { val ids = l.map { it.id }.toSet(); downloads = downloads.filter { it.id !in ids }; ids.filter { it != Hub.current?.id }.forEach(Audio::delete); save() }

    fun playlist(id: String) = playlists.firstOrNull { it.id == id }
    fun newPlaylist(name: String, l: List<Track> = emptyList()) = Playlist(name = name.trim().ifEmpty { "My Playlist #${playlists.size + 1}" }, tracks = l).also { playlists = playlists + it; save() }
    private fun change(id: String, f: (Playlist) -> Playlist) { playlists = playlists.map { if (it.id == id) f(it) else it }; save() }
    fun add(l: List<Track>, id: String) = change(id) { p -> p.copy(tracks = p.tracks + l.filter { t -> p.tracks.none { it.id == t.id } }) }
    fun remove(t: Track, id: String) = change(id) { p -> p.copy(tracks = p.tracks.filter { it.id != t.id }) }
    fun rename(id: String, name: String) { if (name.isNotBlank()) change(id) { it.copy(name = name.trim()) } }
    fun deletePlaylist(id: String) { playlists = playlists.filter { it.id != id }; save() }
}
