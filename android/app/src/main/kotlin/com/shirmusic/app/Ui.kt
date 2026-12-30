package com.shirmusic.app

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color as AColor
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import coil3.SingletonImageLoader
import coil3.compose.AsyncImage
import coil3.request.*
import coil3.toBitmap
import kotlinx.coroutines.*

// Spotify theme, the same colours as on the iPhone.
val Green = Color(0xFF1DB954); val Base = Color(0xFF121212); val Card = Color(0xFF282828); val Gray = Color(0xFFB3B3B3)

enum class Tab(val label: String) { HOME("Home"), SEARCH("Search"), LIBRARY("Your Library"), SETTINGS("Settings") }
sealed interface Route {
    data class Album(val id: String, val hint: AlbumItem? = null) : Route
    data class SongAlbum(val t: Track) : Route
    data class Artist(val a: ArtistItem) : Route
    data class ListPage(val id: String) : Route
    data class Theme(val title: String, val query: String) : Route
    data object Liked : Route
    data object Downloads : Route
}
object Nav {
    var tab by mutableStateOf(Tab.HOME)
    val stacks = Tab.entries.associateWith { mutableStateListOf<Route>() }
    /** Tapping the tab you're on goes back to its first page, then to the top. */
    var again by mutableIntStateOf(0)
    val stack get() = stacks.getValue(tab)
    var deeper by mutableStateOf(true); private set
    fun open(r: Route) { Sheet.close(); Menu.close(); if (stack.lastOrNull() != r) { deeper = true; stack += r } }
    fun back() { deeper = false; stack.removeLastOrNull() }
    fun pick(t: Tab) { Sheet.close(); if (t == tab) { deeper = false; if (stack.isEmpty()) again++ else stack.clear() } else tab = t }
    fun album(a: AlbumItem) = open(Route.Album(a.id, a))
    /** One singer: his page. Several: the list of them, to pick from. */
    fun artists(all: List<ArtistRef>) { val l = all.filter { it.name.isNotEmpty() && K.ok(ArtistItem(it.id, it.name)) }.distinctBy { it.id.ifEmpty { it.name } }; if (l.size > 1) Menu.artists = l else artist(l.firstOrNull() ?: all.firstOrNull()) }
    fun artist(r: ArtistRef?) { val a = r ?: return; if (a.id.startsWith("UC") || Uploads.isArtist(a.id)) open(Route.Artist(ArtistItem(a.id, a.name))) else main.launch {
        try { Engine.search(a.name, "artist").artists.firstOrNull { K.ok(it) && it.name.equals(a.name, true) }?.let { open(Route.Artist(it)) } } catch (_: java.io.IOException) {} } }
}
object Menu {
    var artists by mutableStateOf<List<ArtistRef>?>(null)
    var track by mutableStateOf<Track?>(null); var inPlaylist by mutableStateOf<String?>(null); var adding by mutableStateOf<List<Track>?>(null); var devices by mutableStateOf(false)
    fun open(t: Track, playlist: String? = null) { track = t; inPlaylist = playlist }
    fun close() { artists = null; track = null; adding = null; devices = false }
}

/** Presses in a little under the finger. */
@Composable fun Modifier.press(label: String? = null, onLong: (() -> Unit)? = null, enabled: Boolean = true, f: () -> Unit): Modifier {
    val src = remember { MutableInteractionSource() }; val down by src.collectIsPressedAsState()
    val s by animateFloatAsState(if (down) 0.96f else 1f, spring(0.7f, 700f), label = "press")
    return this.graphicsLayer { scaleX = s; scaleY = s; alpha = if (down) 0.8f else 1f }.combinedClickable(src, null, enabled = enabled, onClickLabel = label, onLongClick = onLong, onClick = f)
}
@Composable fun T(s: String, size: Int = 14, w: FontWeight = FontWeight.Normal, c: Color = Color.White, lines: Int = 1, m: Modifier = Modifier, align: TextAlign? = null) =
    Text(s, m, c, fontSize = size.sp, fontWeight = w, maxLines = lines, overflow = TextOverflow.Ellipsis, textAlign = align, lineHeight = (size * 1.25f).sp)
@Composable fun IconBtn(i: ImageVector, label: String, c: Color = Color.White, size: Int = 24, box: Int = 44, m: Modifier = Modifier, f: () -> Unit) =
    Box(m.size(box.dp).press(label, f = f).semantics { contentDescription = label; role = Role.Button }, Alignment.Center) { Icon(i, null, Modifier.size(size.dp), c) }
@Composable fun Art(url: String, size: Dp, round: Boolean = false, corner: Int = 4, m: Modifier = Modifier) {
    val px = if (size > 200.dp) 720 else if (size > 90.dp) 360 else 160
    val shape = if (round) CircleShape else RoundedCornerShape(corner.dp)
    Box(m.size(size).clip(shape).background(Card), Alignment.Center) {
        Icon(if (round) Icons.Rounded.Person else Icons.Rounded.MusicNote, null, Modifier.fillMaxSize(0.4f), Color(0xFF5A5A5A))
        AsyncImage(artUrl(url, px), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}
@Composable fun Spinner(m: Modifier = Modifier) = Box(m.fillMaxWidth().padding(40.dp), Alignment.Center) { CircularProgressIndicator(Modifier.size(28.dp), Green, 3.dp) }
@Composable fun Retry(text: String, f: () -> Unit) = Column(Modifier.fillMaxWidth().padding(40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    T(text, 15, c = Gray, lines = 3, align = TextAlign.Center); Spacer(Modifier.height(14.dp)); Pill("Try again", f = f) }
@Composable fun Pill(text: String, on: Boolean = false, big: Boolean = false, enabled: Boolean = true, m: Modifier = Modifier, f: () -> Unit) =
    Box(m.then(if (big) Modifier.widthIn(max = 420.dp).fillMaxWidth().height(50.dp) else Modifier).alpha(if (enabled) 1f else 0.5f).press(text, enabled = enabled, f = f).background(if (on) Green else Card, CircleShape).padding(horizontal = 14.dp, vertical = if (big) 0.dp else 7.dp), Alignment.Center) {
        T(text, if (big) 16 else 13, if (big) FontWeight.Bold else FontWeight.Medium, if (on) Color.Black else Color.White) }
private fun Modifier.alpha(a: Float) = graphicsLayer { alpha = a }

/** A deep colour from a cover, for page tops and the player. */
object Tint {
    private val known = object : LinkedHashMap<String, Color>(64, 0.75f, true) { override fun removeEldestEntry(e: MutableMap.MutableEntry<String, Color>?) = size > 200 }
    fun ready(url: String) = known[url]
    suspend fun of(url: String): Color? {
        known[url]?.let { return it }; val u = artUrl(url, 120) ?: return null
        val r = SingletonImageLoader.get(app).execute(ImageRequest.Builder(app).data(u).size(64).allowHardware(false).build()) as? SuccessResult ?: return null
        return withContext(Dispatchers.Default) {
            val b = r.image.toBitmap().let { if (it.config == Bitmap.Config.HARDWARE) it.copy(Bitmap.Config.ARGB_8888, false) else it }
            var rr = 0L; var g = 0L; var bl = 0L; val px = IntArray(b.width * b.height); b.getPixels(px, 0, b.width, 0, 0, b.width, b.height)
            px.forEach { rr += AColor.red(it); g += AColor.green(it); bl += AColor.blue(it) }; val n = px.size.coerceAtLeast(1)
            val h = FloatArray(3); AColor.RGBToHSV((rr / n).toInt(), (g / n).toInt(), (bl / n).toInt(), h)
            Color(AColor.HSVToColor(floatArrayOf(h[0], h[1].coerceIn(0.12f, 0.65f), (h[2] * 0.85f).coerceIn(0.3f, 0.52f))))
        }.also { known[url] = it }
    }
}
@Composable fun tint(url: String?, fallback: Color = Color(0xFF474749)): Color {
    var c by remember { mutableStateOf(url?.let(Tint::ready) ?: fallback) }
    LaunchedEffect(url) { if (!url.isNullOrEmpty()) Tint.of(url)?.let { c = it } }
    return animateColorAsState(c, tween(400), label = "tint").value
}

// MARK: Rows, cards and shelves
@Composable fun SongRow(t: Track, art: Boolean = true, playlist: String? = null, sub: String? = null, f: () -> Unit) {
    val on = Hub.current?.id == t.id
    Row(Modifier.fillMaxWidth().press("Play", { Menu.open(t, playlist) }, f = f).padding(start = 16.dp, end = 4.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        if (art) { Art(t.art, 50.dp); Spacer(Modifier.width(12.dp)) }
        Column(Modifier.weight(1f)) {
            T(t.title, 16, c = if (on) Green else Color.White)
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (Library.isDownloaded(t.id)) { Icon(Icons.Rounded.DownloadForOffline, "Downloaded", Modifier.size(14.dp), Green); Spacer(Modifier.width(4.dp)) }
                T(sub ?: t.artistLine, 13, c = Gray)
            }
        }
        IconBtn(Icons.Rounded.MoreVert, "More for ${t.title}", Gray, 20) { Menu.open(t, playlist) }
    }
}
@Composable fun Shelf(title: String, content: LazyListScope.() -> Unit) = Column {
    T(title, 20, FontWeight.Bold, m = Modifier.padding(horizontal = 16.dp).semantics { heading() }); Spacer(Modifier.height(12.dp))
    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), content = content)
}
@Composable private fun BigCard(kind: String, title: String, sub: String, art: String, long: (() -> Unit)? = null, f: () -> Unit) = Column(Modifier.width(140.dp).press(title, long, f = f)) {
    Art(art, 140.dp); Spacer(Modifier.height(8.dp)); T(kind, 12, c = Gray); T(title, 13, FontWeight.Bold); T(sub, 13, c = Gray, lines = 2) }
/** Like Spotify: a song's card opens its album or single. */
@Composable fun SongCard(t: Track) = BigCard(if (t.videoType == "video") "Music video" else "Song", t.title, t.artistLine, t.art, { Menu.open(t) }) { if (t.videoType == "video") Hub.play(listOf(t)) else Nav.open(Route.SongAlbum(t)) }
@Composable fun AlbumCard(a: AlbumItem) = BigCard(a.kind ?: "Album", a.title, a.artistLine, a.thumb) { Nav.album(a) }
@Composable fun ArtistCard(a: ArtistItem) = Column(Modifier.width(140.dp).press(a.name) { Nav.open(Route.Artist(a)) }, horizontalAlignment = Alignment.CenterHorizontally) {
    Art(a.thumb, 140.dp, true); Spacer(Modifier.height(8.dp)); T(a.name, 14, FontWeight.SemiBold); T("Artist", 12, c = Gray) }

@Composable fun PlaylistCover(p: Playlist, size: Dp) {
    val l = p.tracks.map { it.art }.distinct()
    if (l.size < 4) Art(l.firstOrNull() ?: "", size)
    else Column(Modifier.size(size).clip(RoundedCornerShape(4.dp))) { for (r in 0..1) Row { for (c in 0..1) Art(l[r * 2 + c], size / 2, corner = 0) } }
}
@Composable fun DrawnCover(size: Dp, colors: List<Color>, icon: ImageVector) = Box(Modifier.size(size).clip(RoundedCornerShape(4.dp)).background(Brush.linearGradient(colors)), Alignment.Center) { Icon(icon, null, Modifier.size(size * 0.38f), Color.White) }
@Composable fun LikedCover(size: Dp) = DrawnCover(size, listOf(Color(0xFF4521F2), Color(0xFF99BFF2)), Icons.Rounded.Favorite)
@Composable fun DownloadsCover(size: Dp) = DrawnCover(size, listOf(Color(0xFF0D734D), Green), Icons.Rounded.ArrowDownward)

// MARK: Menus
fun share(link: String, title: String) = app.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, link), title).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
fun songLink(id: String) = if (Uploads.isSong(id)) "https://site.shir.invalid" else "https://music.youtube.com/watch?v=$id"
fun albumLink(id: String) = if (Uploads.isAlbum(id)) "https://site.shir.invalid" else "https://music.youtube.com/browse/$id"
@Composable private fun Item(i: ImageVector, text: String, c: Color = Color.White, f: () -> Unit) = Row(Modifier.fillMaxWidth().press(text, f = f).padding(horizontal = 20.dp, vertical = 13.dp), verticalAlignment = Alignment.CenterVertically) {
    Icon(i, null, Modifier.size(24.dp), if (c == Color.White) Gray else c); Spacer(Modifier.width(18.dp)); T(text, 16) }
@Composable fun Menus() {
    Menu.track?.let { t -> ModalBottomSheet({ Menu.track = null }, containerColor = Color(0xFF1F1F1F), contentColor = Color.White) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 20.dp)) {
            Row(Modifier.padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) { Art(t.art, 48.dp); Spacer(Modifier.width(12.dp)); Column { T(t.title, 16, FontWeight.Bold); T(t.artistLine, 13, c = Gray) } }
            HorizontalDivider(Modifier.padding(vertical = 6.dp), color = Color(0x22FFFFFF))
            val liked = Library.isLiked(t.id); val down = Library.downloads.any { it.id == t.id }; fun act(f: () -> Unit) { f(); Menu.close() }
            Item(if (liked) Icons.Rounded.CheckCircle else Icons.Rounded.AddCircleOutline, if (liked) "Remove from Liked Songs" else "Add to Liked Songs", if (liked) Green else Color.White) { act { Library.toggleLike(t) } }
            Item(Icons.AutoMirrored.Rounded.PlaylistAdd, "Add to playlist") { Menu.adding = listOf(t); Menu.track = null }
            Menu.inPlaylist?.let { p -> Item(Icons.Rounded.RemoveCircleOutline, "Remove from this playlist") { act { Library.remove(t, p) } } }
            Item(Icons.AutoMirrored.Rounded.PlaylistPlay, "Play next") { act { Hub.playNext(t) } }
            Item(Icons.AutoMirrored.Rounded.QueueMusic, "Add to queue") { act { Hub.addToQueue(listOf(t)) } }
            Item(Icons.Rounded.DownloadForOffline, if (down) "Remove download" else "Download", if (down) Green else Color.White) { act { if (down) Library.removeDownloads(listOf(t)) else Library.download(listOf(t)) } }
            Item(Icons.Rounded.Album, "Go to album") { Nav.open(Route.SongAlbum(t)) }
            t.artists.take(3).forEach { a -> Item(Icons.Rounded.Person, if (t.artists.size > 1) "Go to ${a.name}" else "Go to artist") { Menu.close(); Nav.artist(a) } }
            Item(Icons.Rounded.Share, "Share") { act { share(songLink(t.id), t.title) } }
        } } }
    Menu.artists?.let { l -> ModalBottomSheet({ Menu.artists = null }, containerColor = Color(0xFF1F1F1F), contentColor = Color.White) { Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 20.dp)) {
        T("Artists", 17, FontWeight.Bold, m = Modifier.align(Alignment.CenterHorizontally).padding(bottom = 14.dp)); HorizontalDivider(color = Color(0x22FFFFFF))
        l.forEach { a -> var photo by remember(a) { mutableStateOf(Engine.knownArtist(a.id)?.thumb ?: "") }
            LaunchedEffect(a) { if (photo.isEmpty()) try { photo = if (a.id.isEmpty()) Engine.search(a.name, "artist").artists.firstOrNull { K.ok(it) && it.name.equals(a.name, true) }?.thumb ?: "" else Engine.artist(a.id).thumb } catch (_: java.io.IOException) {} }
            Row(Modifier.fillMaxWidth().press(a.name) { Menu.close(); Nav.artist(a) }.padding(horizontal = 20.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) { Box(Modifier.clip(CircleShape)) { Art(photo, 52.dp) }; Spacer(Modifier.width(14.dp)); T(a.name, 17, m = Modifier.weight(1f)); Icon(Icons.Rounded.ChevronRight, null, tint = Gray) } }
    } } }
    Menu.adding?.let { l -> var naming by remember { mutableStateOf(false) }
        if (naming) NameDialog("New playlist", "", { Menu.adding = null }) { Library.newPlaylist(it, l); Menu.adding = null }
        else ModalBottomSheet({ Menu.adding = null }, containerColor = Color(0xFF1F1F1F), contentColor = Color.White) { LazyColumn(Modifier.padding(bottom = 20.dp)) {
            item { T("Add to playlist", 18, FontWeight.Bold, m = Modifier.padding(20.dp, 4.dp)) }
            item { Item(Icons.Rounded.Add, "New playlist") { naming = true } }
            items(Library.playlists, { it.id }) { p -> Row(Modifier.fillMaxWidth().press(p.name) { Library.add(l, p.id); Menu.adding = null }.padding(20.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) { PlaylistCover(p, 48.dp); Spacer(Modifier.width(12.dp)); Column { T(p.name, 16); T("${p.tracks.size} songs", 13, c = Gray) } } }
        } } }
    if (Menu.devices) ModalBottomSheet({ Menu.devices = false }, containerColor = Color(0xFF1F1F1F), contentColor = Color.White) { Column(Modifier.padding(20.dp, 0.dp, 20.dp, 28.dp)) {
        val away = Connect.remote; T(if (away != null) "Playing on ${away.name}" else "This phone", 20, FontWeight.Bold); Spacer(Modifier.height(10.dp))
        val others = Connect.devices.filter { it.online }
        if (away != null) Item(Icons.Rounded.Smartphone, "Play on this phone") { Connect.playHere(away); Menu.close() }
        others.filter { it.id != away?.id }.forEach { d -> Item(Icons.Rounded.Devices, "Play on ${d.name}") { Connect.playThere(d); Menu.close() } }
        if (others.isEmpty()) T("Open Shir on another device with the same account and it shows here.", 14, c = Gray, lines = 3)
    } }
}
@Composable fun NameDialog(title: String, was: String, close: () -> Unit, ok: (String) -> Unit) { var v by remember { mutableStateOf(was) }
    AlertDialog(close, { TextButton({ ok(v); close() }) { T("Save", 15, FontWeight.Bold, Green) } }, dismissButton = { TextButton(close) { T("Cancel", 15) } }, title = { T(title, 20, FontWeight.Bold) }, containerColor = Card,
        text = { OutlinedTextField(v, { v = it }, singleLine = true, colors = OutlinedTextFieldDefaults.colors(focusedBorderColor = Green, cursorColor = Green, focusedTextColor = Color.White, unfocusedTextColor = Color.White)) }) }
