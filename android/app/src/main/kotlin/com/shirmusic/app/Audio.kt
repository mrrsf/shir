package com.shirmusic.app

import android.net.Uri
import androidx.compose.runtime.mutableStateMapOf
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSourceException
import androidx.media3.datasource.DataSpec
import kotlinx.coroutines.*
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** Songs' sound: fetched once into a file, playable while it's still coming in. Downloads are the same files, kept. */
object Audio {
    private val dir by lazy { File(app.filesDir, "Audio").apply { mkdirs() } }
    fun file(id: String) = File(dir, id.filter { it.isLetterOrDigit() || it == '-' || it == '_' } + ".m4a")
    /** Which songs are on the phone, for the green arrows. */
    val here = mutableStateMapOf<String, Boolean>()
    fun load() { dir.listFiles()?.forEach { if (it.extension == "part") it.delete() else here[it.nameWithoutExtension] = true } }
    fun has(id: String) = here[id] == true
    fun delete(id: String) { file(id).delete(); here.remove(id) }

    private val jobs = ConcurrentHashMap<String, Job>()
    fun byEngineId(k: String) = jobs.values.firstOrNull { it.key == k }
    fun job(id: String): Job = synchronized(jobs) { jobs[id]?.takeIf { it.error == null } ?: Job(id).also { jobs[id] = it; it.begin() } }
    fun engineLost() = jobs.values.filter { !it.native }.forEach { it.fail("engine restarted") }

    class Job(val id: String) {
        val key: String = UUID.randomUUID().toString()
        private val part = File(dir, "${file(id).nameWithoutExtension}-${key.take(8)}.part")
        private val out by lazy { RandomAccessFile(part, "rw") }
        private val lock = Object()
        @Volatile var length = 0L; private set
        @Volatile var written = 0L; private set
        @Volatile var done = false; private set
        @Volatile var error: String? = null; private set
        @Volatile var native = false
        private var known = false

        /** Test builds only: YouTube gives no songs to GitHub's servers, so the check there plays a sample, arriving bit by bit. */
        private fun sample(): Boolean {
            val f = File(app.getExternalFilesDir(null) ?: return false, "sample.m4a"); if (!f.exists()) return false
            native = true; main.launch(Dispatchers.IO) { val b = f.readBytes(); started(b.size.toLong()); b.toList().chunked(65_536).forEach { append(it.toByteArray()); delay(150) }; complete() }; return true
        }
        fun begin() { if (BuildConfig.LAB && sample()) return
            if (Uploads.isSong(id)) { native = true; main.launch { Uploads.fetch(this@Job) } } else Engine.tell("fetchAudio", key, id) }
        fun started(n: Long) = synchronized(lock) { length = n; known = true; lock.notifyAll() }
        fun append(b: ByteArray) = synchronized(lock) { if (error != null || done) return; try { out.seek(written); out.write(b); written += b.size } catch (e: IOException) { error = "no room on the phone" }; lock.notifyAll() }
        fun complete() {
            synchronized(lock) {
                if (error != null || done) return
                if (written == 0L || (length > 0 && written < length)) { fail("cut off at $written of $length"); return }
                length = written; done = true; out.close(); part.renameTo(file(id)); lock.notifyAll()
            }
            jobs.remove(id, this); main.launch { here[id] = true; if (jobs.isEmpty()) trim() }
        }
        fun fail(why: String) {
            synchronized(lock) { if (done || error != null) return; error = why; try { out.close() } catch (_: IOException) {}; part.delete(); lock.notifyAll() }
            jobs.remove(id, this); Log.add("sound of $id: $why")
        }
        /** Waits for the length; -1 if YouTube doesn't say. */
        fun awaitLength(): Long = synchronized(lock) { waitFor { known || written > 0 }; if (length > 0) length else -1 }
        /** Reads what's there at [at], waiting for it to arrive; -1 at the end. */
        fun read(at: Long, b: ByteArray, off: Int, len: Int, from: RandomAccessFile?): Pair<Int, RandomAccessFile?> {
            synchronized(lock) { waitFor { written > at || done || (length in 1..at) }; if (at >= written) return -1 to from }
            val f = from ?: RandomAccessFile(if (done) file(id) else part, "r")
            f.seek(at); return f.read(b, off, minOf(len.toLong(), written - at).toInt()) to f
        }
        private fun waitFor(ok: () -> Boolean) {
            var last = written; var until = now() + 45_000
            while (!ok()) {
                error?.let { throw IOException(it) }
                if (written != last) { last = written; until = now() + 45_000 }
                if (now() > until) throw IOException("the song didn't arrive")
                try { lock.wait(1000) } catch (e: InterruptedException) { throw InterruptedIOException() }
            }
        }

        // A plain link: the first piece with a check that YouTube serves past the first megabyte, then the rest, four pieces at once.
        fun direct(url: String, total: Long) {
            native = true
            main.launch(Dispatchers.IO) {
                try { coroutineScope {
                    if (total <= 0) throw IOException("no length")
                    val probe = if (total > 1_200_000) async { piece(url, 1_100_000, 1_100_001) } else null
                    val head = piece(url, 0, minOf(total, 262_144) - 1); if (probe != null) probe.await()
                    started(total); append(head)
                    val starts = generateSequence(head.size.toLong()) { it + PIECE }.takeWhile { it < total }.toList()
                    val coming = HashMap<Int, Deferred<ByteArray>>()
                    for (i in starts.indices) {
                        for (k in i until minOf(starts.size, i + 4)) coming.getOrPut(k) { async { patient(url, starts[k], minOf(total, starts[k] + PIECE) - 1) } }
                        append(coming.remove(i)!!.await()); if (error != null) throw IOException(error)
                    }
                    complete()
                } } catch (e: CancellationException) { throw e } catch (e: Exception) {
                    if (written == 0L) { Log.add("direct off for $id: ${e.message}"); native = false; Engine.tell("fetchAudio", key, id, true) } else fail(e.message ?: "network")
                }
            }
        }
        private suspend fun piece(url: String, a: Long, b: Long): ByteArray = Net.run(Request.Builder().url(url).header("Range", "bytes=$a-$b").header("User-Agent", UA).build()).use {
            if (it.code != 206 && it.code != 200) throw Refused(it.code); it.body!!.bytes() }
        /** Patchy signal: this piece again for a while, instead of giving up the song. */
        private suspend fun patient(url: String, a: Long, b: Long): ByteArray {
            for (w in longArrayOf(0, 500, 1000, 2000, 4000, 6000)) { delay(w); try { val d = piece(url, a, b); if (d.size.toLong() == b - a + 1) return d } catch (e: Refused) { if (e.code == 403 || e.code == 410) throw e } catch (e: IOException) {} }
            throw IOException("piece $a didn't arrive")
        }
    }
    class Refused(val code: Int) : IOException("refused $code")
    private const val PIECE = 524_288L
    const val UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    /** Songs that were only played (not downloaded) take up 300 MB at most; the oldest go first. */
    fun trim() {
        val keep = Library.downloads.map { it.id }.toSet() + Hub.queue.map { it.id }
        main.launch(Dispatchers.IO) {
            val l = dir.listFiles().orEmpty().filter { it.extension == "m4a" && it.nameWithoutExtension !in keep }.sortedBy { it.lastModified() }
            var total = l.sumOf { it.length() }
            for (f in l) { if (total <= 300L * 1024 * 1024) break; total -= f.length(); f.delete(); withContext(Dispatchers.Main) { here.remove(f.nameWithoutExtension) } }
        }
    }

    /** Gives the player "shir://song/ID" from the file, or from the job that's fetching it. */
    class Source : BaseDataSource(true) {
        private var uri: Uri? = null; private var job: Job? = null; private var f: RandomAccessFile? = null; private var at = 0L; private var left = 0L; private var open = false
        override fun open(s: DataSpec): Long {
            uri = s.uri; val id = s.uri.lastPathSegment!!; at = s.position
            transferInitializing(s)
            val file = file(id); val total: Long
            if (file.exists()) { f = RandomAccessFile(file, "r"); total = file.length(); file.setLastModified(now()) } else { job = job(id); total = job!!.awaitLength() }
            if (total >= 0 && at > total) throw DataSourceException(PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE)
            left = if (s.length != C.LENGTH_UNSET.toLong()) s.length else if (total >= 0) total - at else C.LENGTH_UNSET.toLong()
            open = true; transferStarted(s); return left
        }
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0; if (left == 0L) return C.RESULT_END_OF_INPUT
            val want = if (left > 0) minOf(len.toLong(), left).toInt() else len
            val j = job; val n = if (j == null) { f!!.seek(at); f!!.read(b, off, want) } else j.read(at, b, off, want, f).let { f = it.second; it.first }
            if (n <= 0) return C.RESULT_END_OF_INPUT
            at += n; if (left > 0) left -= n; bytesTransferred(n); return n
        }
        override fun getUri() = uri
        override fun close() { try { f?.close() } finally { f = null; job = null; uri = null; if (open) { open = false; transferEnded() } } }
        class Factory : DataSource.Factory { override fun createDataSource() = Source() }
    }
}
