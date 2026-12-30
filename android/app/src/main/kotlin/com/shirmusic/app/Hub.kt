package com.shirmusic.app

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.*
import androidx.media3.common.*
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

/** What's playing. The screens, the lock screen, headphones and other devices all go through here. */
object Hub {
    val queue = mutableStateListOf<Track>()
    var index by mutableIntStateOf(0); private set
    var playing by mutableStateOf(false); private set
    var loading by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null); private set
    var duration by mutableDoubleStateOf(0.0); private set
    var shuffle by mutableStateOf(false); private set
    var repeat by mutableIntStateOf(0); private set        // 0 off, 1 everything, 2 this song (as on the iPhone)
    val current: Track? get() = queue.getOrNull(index)
    val time: Double get() = exo.currentPosition / 1000.0
    private var failed = 0; private var fetchingMore = false

    val exo: ExoPlayer by lazy {
        ExoPlayer.Builder(app)
            .setMediaSourceFactory(DefaultMediaSourceFactory(Audio.Source.Factory()))
            .setLoadControl(DefaultLoadControl.Builder().setBufferDurationsMs(50_000, 120_000, 700, 1_500).build())
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), true)
            .setHandleAudioBecomingNoisy(true).setWakeMode(C.WAKE_MODE_NETWORK).build().also { it.addListener(listener) }
    }
    private val listener = object : Player.Listener {
        override fun onMediaItemTransition(m: MediaItem?, reason: Int) {
            index = exo.currentMediaItemIndex; duration = current?.duration?.toDouble() ?: 0.0; error = null
            current?.let { if (reason != Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED) started(it) }
            more()
        }
        override fun onIsPlayingChanged(on: Boolean) { playing = exo.playWhenReady && exo.playbackState != Player.STATE_ENDED; if (on) failed = 0; changed() }
        override fun onPlayWhenReadyChanged(on: Boolean, r: Int) { playing = on; changed() }
        override fun onPlaybackStateChanged(s: Int) {
            loading = s == Player.STATE_BUFFERING && exo.playWhenReady
            if (s == Player.STATE_READY && exo.duration > 0) duration = exo.duration / 1000.0
            if (s == Player.STATE_ENDED) { playing = false; changed() }
        }
        override fun onPositionDiscontinuity(a: Player.PositionInfo, b: Player.PositionInfo, r: Int) { if (r == Player.DISCONTINUITY_REASON_SEEK) changed() }
        override fun onPlayerError(e: PlaybackException) {
            Log.add("player: ${e.errorCodeName} ${e.cause?.message}"); failed++
            // Once more; then on to the next song. After a few in a row it's the connection, so stop.
            when { failed == 1 -> main.launch { delay(700); exo.prepare() }
                failed < 4 && exo.hasNextMediaItem() -> { exo.seekToNextMediaItem(); exo.prepare() }
                else -> { failed = 0; error = "Couldn't play this. Check your internet."; exo.pause() } }
        }
    }
    init { main.launch { while (true) { delay(1000); if (exo.isPlaying) current?.let { PlayLog.tick(it, time, duration) } } } }

    private fun item(t: Track) = MediaItem.Builder().setMediaId(t.id).setUri(Uri.parse("shir://song/${t.id}")).setMimeType(MimeTypes.AUDIO_MP4)
        .setMediaMetadata(MediaMetadata.Builder().setTitle(t.title).setArtist(t.artistLine).setAlbumTitle(t.album?.name).setArtworkUri(artUrl(t.art)?.let(Uri::parse)).build()).build()

    fun play(list: List<Track>, at: Int = 0, from: Double = 0.0, start: Boolean = true) {
        val first = list.getOrNull(at) ?: return
        val l = list.filter { it.id == first.id || K.ok(it) }; val i = l.indexOf(first).coerceAtLeast(0)
        if (!K.ok(first)) { error = "This song isn't in Shir."; return }
        connect(); failed = 0; error = null
        queue.clear(); queue += l; index = i
        exo.setMediaItems(l.map(::item), i, (from * 1000).toLong()); exo.prepare(); exo.playWhenReady = start
        duration = first.duration.toDouble(); if (start) started(first); more()
    }
    private fun started(t: Track) { Library.played(t); PlayLog.newPlay(t); Activity.trackChanged(t); Connect.changed(); save() }
    private fun changed() { Connect.changed(); Activity.changed(); save() }
    fun toggle() { if (exo.playWhenReady && exo.playbackState != Player.STATE_ENDED) exo.pause() else resume() }
    fun pause() = exo.pause()
    fun resume() { if (current == null) return; connect(); if (exo.playbackState == Player.STATE_IDLE) exo.prepare(); if (exo.playbackState == Player.STATE_ENDED) exo.seekTo(0); exo.play() }
    fun next() { if (exo.hasNextMediaItem()) { exo.seekToNextMediaItem(); resume() } }
    fun previous() { if (time > 3 || !exo.hasPreviousMediaItem()) exo.seekTo(0) else exo.seekToPreviousMediaItem() }
    fun seek(s: Double) = exo.seekTo((s * 1000).toLong())
    fun jump(i: Int) { exo.seekToDefaultPosition(i); resume() }
    fun setShuffled(on: Boolean) { shuffle = on; exo.shuffleModeEnabled = on; Connect.changed() }
    fun setAgain(n: Int) { repeat = n; exo.repeatMode = intArrayOf(Player.REPEAT_MODE_OFF, Player.REPEAT_MODE_ALL, Player.REPEAT_MODE_ONE)[n]; Connect.changed() }
    fun playNext(t: Track) { if (current == null) return play(listOf(t)); queue.add(index + 1, t); exo.addMediaItem(index + 1, item(t)) }
    fun addToQueue(l: List<Track>) { val ok = l.filter(K::ok); if (current == null) return play(ok); queue += ok; exo.addMediaItems(ok.map(::item)) }
    fun remove(i: Int) { if (i == index || i !in queue.indices) return; queue.removeAt(i); if (i < index) index--; exo.removeMediaItem(i) }
    fun clearQueue() { val t = current ?: return; if (index + 1 < queue.size) { exo.removeMediaItems(index + 1, queue.size); queue.removeRange(index + 1, queue.size) }; if (current?.id != t.id) index = exo.currentMediaItemIndex }
    fun stop() { exo.stop(); exo.clearMediaItems(); queue.clear(); index = 0; playing = false; duration = 0.0; Prefs.set("session", null) }
    /** A song that's no longer allowed stops at once. */
    fun recheck() { val i = queue.indices.reversed().filter { it != index && !K.ok(queue[it]) }; i.forEach(::remove); current?.let { if (!K.ok(it)) { if (exo.hasNextMediaItem()) next() else stop() } } }

    /** When the list runs out, music like the last song goes on. */
    private fun more() {
        val last = queue.lastOrNull() ?: return
        if (repeat != 0 || shuffle || index < queue.size - 2 || fetchingMore) return
        fetchingMore = true
        main.launch {
            try {
                val have = queue.map { it.id }.toSet(); val l = Engine.upNext(last.id).filter { it.id !in have && K.ok(it) }.take(25)
                if (queue.lastOrNull()?.id == last.id && l.isNotEmpty()) { queue += l; exo.addMediaItems(l.map(::item)) }
            } catch (e: Exception) { if (e is CancellationException) throw e } finally { fetchingMore = false }
        }
    }

    // MARK: Where you were, for next time
    @Serializable private data class Session(val queue: List<Track>, val index: Int, val time: Double)
    fun save() { if (queue.isEmpty()) return; val lo = maxOf(0, index - 20); Prefs.set("session", json.encodeToString(Session(queue.subList(lo, minOf(queue.size, index + 80)).toList(), index - lo, time))) }
    fun restore() { if (current != null) return; val s = Prefs.get("session")?.let { try { json.decodeFromString<Session>(it) } catch (_: Exception) { null } } ?: return; if (s.queue.getOrNull(s.index)?.let(K::ok) == true) play(s.queue, s.index, s.time, start = false) }

    private var controller: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
    /** Connecting starts the service that keeps music going with Shir closed, and the lock screen controls. */
    fun connect() { if (controller == null) controller = MediaController.Builder(app, SessionToken(app, ComponentName(app, PlaybackService::class.java))).buildAsync() }
    fun disconnected() { controller?.let(MediaController::releaseFuture); controller = null }
}

class PlaybackService : MediaSessionService() {
    private var session: MediaSession? = null
    override fun onCreate() {
        super.onCreate()
        setMediaNotificationProvider(DefaultMediaNotificationProvider.Builder(this).build().apply { setSmallIcon(R.drawable.ic_note) })
        session = MediaSession.Builder(this, Hub.exo).setSessionActivity(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).putExtra("player", true), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)).build()
    }
    override fun onGetSession(c: MediaSession.ControllerInfo) = session
    override fun onTaskRemoved(i: Intent?) { if (!Hub.exo.isPlaying) { Hub.save(); stopSelf() } }
    override fun onDestroy() { session?.release(); session = null; Hub.disconnected(); super.onDestroy() }
}
