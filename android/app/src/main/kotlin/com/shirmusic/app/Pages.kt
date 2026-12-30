package com.shirmusic.app

import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import com.shirmusic.kosher.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

val BOTTOM = 150.dp      // room for the small player and the tabs

// MARK: Home
@Composable fun Home() {
    val list = rememberLazyListState(); LaunchedEffect(Nav.again) { if (Nav.again > 0) list.animateScrollToItem(0) }
    LaunchedEffect(Unit) { K.showWaiting() }
    var chip by rememberSaveable { mutableStateOf<Int?>(null) }
    val scope = rememberCoroutineScope(); var pulling by remember { mutableStateOf(false) }
    val rules = K.version; val h = K.home
    PullRefresh(pulling, { scope.launch { pulling = true; K.freshen(); K.loadHome(true); pulling = false } }) {
        LazyColumn(Modifier.fillMaxSize(), list, contentPadding = WindowInsets.statusBars.asPaddingValues().let { PaddingValues(top = it.calculateTopPadding() + 10.dp, bottom = BOTTOM) }, verticalArrangement = Arrangement.spacedBy(24.dp)) {
            item { LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                item { Avatar(32.dp) { Nav.pick(Tab.SETTINGS) } }
                item { Pill("All", chip == null) { chip = null } }
                itemsIndexed(HomeFeed.themes) { i, t -> Pill(t.first, chip == i) { chip = if (chip == i) null else i } }
            } }
            val c = chip
            if (c != null) { item(key = "chip$c") { ThemeSongs(HomeFeed.themes[c].first, HomeFeed.themes[c].second) }; return@LazyColumn }
            if (h == null) { item { Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) { Spinner(); if (K.loadingHome || !Engine.isReady) T("Building your kosher home page…", 14, c = Gray) else Retry("Home couldn't be loaded.") { scope.launch { K.loadHome(true) } } } }; return@LazyColumn }
            val f = K.filter; rules.let {}
            fun tile(t: HomeFeed.Tile) = t.artist?.let(f::allows) ?: t.song?.let(f::shows) ?: t.album?.let(f::shows) ?: false
            item { Column(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) { h.speedDial.filter(::tile).take(8).chunked(2).forEach { r -> Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { r.forEach { Tile(it, Modifier.weight(1f)) }; if (r.size == 1) Spacer(Modifier.weight(1f)) } } } }
            val recent = Library.recent.filter(K::ok).take(15)
            if (recent.isNotEmpty()) item { Shelf("Jump back in") { items(recent, { it.id }) { SongCard(it) } } }
            val year = java.time.Year.now().value
            val latest = (Uploads.fresh + h.latest.filter { (it.year?.toIntOrNull() ?: 0) >= year - 1 && f.shows(it) }.map { it.item() }).filter(K::ok).distinctBy { it.id }
            latest.firstOrNull()?.let { a -> item { NewRelease(a) } }
            if (latest.size > 2) item { Shelf("New releases for you") { items(latest.drop(1), { it.id }) { AlbumCard(it) } } }
            fun songs(title: String, l: List<KosherSong>, least: Int = 4) { val x = l.filter(f::shows).map { it.track() }.distinctBy { it.id }; if (x.size >= least) item(key = title) { Shelf(title) { items(x, { it.id }) { SongCard(it) } } } }
            songs("Made for you", h.quickPicks, 2); songs("Top songs", h.topSongs)
            val albums = h.albums.filter(f::shows).map { it.item() }; if (albums.size >= 4) item { Shelf("Popular albums") { items(albums, { it.id }) { AlbumCard(it) } } }
            h.mixes.forEach { songs(it.title, it.songs) }
            h.sections.forEach { s -> val l = s.items.filter(::tile).distinctBy { it.id }; if (l.size >= 4) item(key = s.title) { Shelf(s.title) { items(l, { it.id }) { t -> t.artist?.let { ArtistCard(it.item()) } ?: t.album?.let { AlbumCard(it.item()) } ?: t.song?.let { SongCard(it.track()) } } } } }
        }
        Box(Modifier.fillMaxWidth().windowInsetsTopHeight(WindowInsets.statusBars).background(Base))
    }
}
@Composable fun PullRefresh(on: Boolean, f: () -> Unit, content: @Composable BoxScope.() -> Unit) = androidx.compose.material3.pulltorefresh.PullToRefreshBox(on, f, content = content)
@Composable fun Avatar(size: Dp, f: () -> Unit) {
    val c = remember(Account.uid) { listOf(0xFF1DB954, 0xFFFA8C33, 0xFF8C73F2, 0xFFF26699, 0xFF40B3F2, 0xFFF2CC40)[Math.floorMod((Account.uid ?: "s").hashCode(), 6)] }
    Box(Modifier.size(size).press("Your account", f = f).background(Color(c), CircleShape), Alignment.Center) { T(Account.initial, (size.value * 0.45f).toInt(), FontWeight.Bold, Color.Black) }
}
@Composable private fun Tile(t: HomeFeed.Tile, m: Modifier) { val title = t.artist?.title ?: t.song?.title ?: t.album?.title ?: ""; val art = t.artist?.thumbnail ?: t.song?.thumbnail ?: t.album?.thumbnail ?: ""
    Row(m.height(48.dp).press(title) { t.artist?.let { Nav.open(Route.Artist(it.item())) } ?: t.album?.let { Nav.album(it.item()) } ?: t.song?.let { Nav.open(Route.SongAlbum(it.track())) } }.clip(RoundedCornerShape(4.dp)).background(Card), verticalAlignment = Alignment.CenterVertically) {
        if (t.artist != null) Art(art, 42.dp, true, m = Modifier.padding(start = 3.dp)) else Art(art, 48.dp, corner = 0)
        T(title, 12, FontWeight.Bold, lines = 2, m = Modifier.padding(horizontal = 8.dp)) } }
@Composable private fun NewRelease(a: AlbumItem) = Column(Modifier.padding(horizontal = 16.dp)) { val scope = rememberCoroutineScope()
    T("New release from", 14, c = Gray); T(a.artists.firstOrNull()?.name ?: "", 22, FontWeight.Bold); Spacer(Modifier.height(12.dp))
    Row(Modifier.widthIn(max = 560.dp).fillMaxWidth().height(160.dp).press(a.title) { Nav.album(a) }.clip(RoundedCornerShape(8.dp)).background(Card)) { Art(a.thumb, 160.dp, corner = 0)
        Column(Modifier.weight(1f).padding(14.dp).fillMaxHeight()) { T(a.kind ?: "Album", 13, c = Gray); T(a.title, 16, FontWeight.Bold, lines = 2); T(a.artistLine, 13, c = Gray); Spacer(Modifier.weight(1f))
            Box(Modifier.align(Alignment.End)) { PlayDot(false, 44, Color.White) { scope.launch { try { Hub.play(Engine.album(a.id).songs.filter(K::ok)) } catch (_: java.io.IOException) {} } } } } } }
@Composable fun PlayDot(playing: Boolean, size: Int = 54, c: Color = Green, f: () -> Unit) = Box(Modifier.size(size.dp).press(if (playing) "Pause" else "Play", f = f).background(c, CircleShape), Alignment.Center) { Icon(if (playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (playing) "Pause" else "Play", Modifier.size((size * 0.58f).dp), Color.Black) }

/** A category: several searches at once, through the filter, shown as they come in. */
private val queries = mapOf(
    "Shabbos Table" to listOf("shabbos zemiros", "shabbos songs", "kah ribon", "yom zeh mechubad", "shalom aleichem song", "lecha dodi"),
    "Chassidic Classics" to listOf("chassidic songs", "chassidish music", "rebbe niggun", "chabad niggunim", "modzitz"),
    "Kumzitz" to listOf("kumzitz", "kumzitz live", "kumzitz medley", "slow jewish songs", "shlomo carlebach songs"),
    "Simcha & Wedding Dance" to listOf("jewish wedding dance", "jewish wedding songs", "simcha dance", "freilach", "od yishama"),
    "Acapella" to listOf("jewish acapella", "acapella sefira", "maccabeats", "acapella shabbos"),
    "Classic Hits" to listOf("classic jewish music", "mbd classics", "avraham fried classics", "shwekey hits", "jewish oldies"),
    "Niggunim" to listOf("niggun", "niggunim", "chassidic niggun", "breslov niggun", "carlebach niggun"))
@Composable fun themeSongs(title: String, q: String): Pair<List<Track>, Boolean> {
    var l by remember(title) { mutableStateOf(K.home?.mixes?.firstOrNull { it.title == title }?.songs.orEmpty().map { it.track() }.filter(K::ok)) }; var done by remember(title) { mutableStateOf(false) }
    LaunchedEffect(title) { coroutineScope { (queries[title] ?: listOf(q, "$q songs", "$q music")).forEach { s -> launch { try { val r = Engine.search(s, "song").songs.filter(K::ok); l = (l + r).distinctBy { it.id } } catch (_: java.io.IOException) {} } } }; done = true }
    return l to done
}
@Composable private fun ThemeSongs(title: String, q: String) { val (l, done) = themeSongs(title, q); Column { T(title, 22, FontWeight.Bold, m = Modifier.padding(16.dp, 0.dp, 16.dp, 8.dp)); l.take(60).forEachIndexed { i, t -> SongRow(t) { Hub.play(l, i) } }; if (!done) Spinner() else if (l.isEmpty()) T("Nothing found. Check your internet.", c = Gray, m = Modifier.padding(16.dp)) } }

// MARK: Album, artist, playlist and the lists
@Composable fun SongsPage(title: String, songs: List<Track>, colour: String? = null, base: Color = Color(0xFF474749), cover: @Composable () -> Unit, meta: @Composable () -> Unit, icons: @Composable RowScope.() -> Unit = {}, art: Boolean = true, playlist: String? = null, note: (@Composable () -> Unit)? = null) {
    val c = if (colour != null) tint(colour, base) else base; val list = rememberLazyListState()
    val up by remember { derivedStateOf { if (list.firstVisibleItemIndex > 0) 2000f else list.firstVisibleItemScrollOffset.toFloat() } }
    val d = LocalDensity.current.density; val past by remember { derivedStateOf { up > 330 * d } }
    val mine = songs.any { it.id == Hub.current?.id } && Hub.queue.firstOrNull()?.let { q -> songs.any { it.id == q.id } } == true
    fun play() { if (mine) Hub.toggle() else { Hub.setShuffled(false); Hub.play(songs) } }
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxWidth().height(440.dp).graphicsLayer { translationY = -up.coerceAtMost(440 * d) * 0.6f }.background(Brush.verticalGradient(listOf(c, c.copy(alpha = 0.45f), Color.Transparent))))
        LazyColumn(Modifier.fillMaxSize(), list, contentPadding = PaddingValues(bottom = BOTTOM)) {
            item { Column(Modifier.statusBarsPadding().padding(16.dp, 44.dp, 16.dp, 8.dp)) {
                Box(Modifier.fillMaxWidth().graphicsLayer { val x = (up / (330 * d)).coerceIn(0f, 1f); scaleX = 1 - x * 0.3f; scaleY = scaleX; alpha = 1 - x * x; translationY = up * 0.35f }, Alignment.Center) { Box(Modifier.shadow(20.dp, RoundedCornerShape(4.dp))) { cover() } }
                Spacer(Modifier.height(18.dp)); T(title, 26, FontWeight.Bold, lines = 3); Spacer(Modifier.height(6.dp)); meta()
                Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) { icons(); Spacer(Modifier.weight(1f))
                    if (songs.isNotEmpty()) { IconBtn(Icons.Rounded.Shuffle, "Shuffle", if (Hub.shuffle && mine) Green else Gray, 26) { if (mine) Hub.setShuffled(!Hub.shuffle) else { Hub.setShuffled(true); Hub.play(songs, songs.indices.random()) } }; Spacer(Modifier.width(8.dp)); PlayDot(mine && Hub.playing) { play() } } }
            } }
            itemsIndexed(songs, { _, t -> t.id }) { i, t -> SongRow(t, art, playlist) { Hub.setShuffled(false); Hub.play(songs, i) } }
            note?.let { n -> item { n() } }
        }
        val bar by animateDpAsState(if (past) 0.dp else (-110).dp, spring(0.85f, 500f), label = "bar")
        Box(Modifier.offset(y = bar).fillMaxWidth().background(c.copy(alpha = 1f).let { Brush.verticalGradient(listOf(it, androidx.compose.ui.graphics.lerp(it, Base, 0.35f))) }).statusBarsPadding().height(54.dp)) {
            T(title, 16, FontWeight.Bold, m = Modifier.align(Alignment.Center).padding(horizontal = 70.dp)); if (songs.isNotEmpty()) Box(Modifier.align(Alignment.CenterEnd).padding(end = 12.dp)) { PlayDot(mine && Hub.playing, 42) { play() } } }
        BackButton()
    }
}
@Composable fun BackButton() = IconBtn(Icons.AutoMirrored.Rounded.ArrowBack, "Back", m = Modifier.statusBarsPadding().padding(4.dp, 5.dp)) { Nav.back() }
fun length(l: List<Track>): String { val s = l.sumOf { it.duration }; return listOfNotNull("${l.size} song${if (l.size == 1) "" else "s"}", if (s < 60) null else if (s >= 3600) "${s / 3600} hr ${s / 60 % 60} min" else "${s / 60} min").joinToString(" • ") }

@Composable fun AlbumScreen(id0: String, hint: AlbumItem?, song: Track?) {
    var id by rememberSaveable { mutableStateOf(id0) }; var page by remember { mutableStateOf(Engine.knownAlbum(id0)) }; var failed by remember { mutableStateOf(false) }; var tries by remember { mutableIntStateOf(0) }; val rules = K.version
    LaunchedEffect(tries) { if (page != null) return@LaunchedEffect; failed = false
        try { if (id.isEmpty()) id = Engine.albumOf(song!!) ?: ""; page = if (id.isEmpty()) AlbumPage(song!!.title, song.artists, "", song.art, listOf(song), "Single") else Engine.album(id) } catch (e: java.io.IOException) { failed = true } }
    LaunchedEffect(page) { page?.let { Engine.prepare(it.songs.filter(K::ok)) } }
    val p = page; val title = p?.title ?: hint?.title ?: song?.album?.name ?: song?.title ?: ""; val artists = p?.artists?.ifEmpty { null } ?: hint?.artists ?: song?.artists ?: emptyList(); val thumb = p?.thumb?.ifEmpty { null } ?: hint?.thumb ?: song?.art ?: ""
    val item = AlbumItem(id, title, artists, p?.year, thumb, p?.kind ?: hint?.kind)
    val songs = remember(p, rules) { if (p != null && K.ok(item)) p.songs.map { if (it.thumb.isEmpty()) it.copy(thumb = thumb) else it }.filter(K::ok) else emptyList() }
    SongsPage(title, songs, thumb, cover = { Art(thumb, 220.dp) }, art = false, meta = {
        artists.firstOrNull()?.let { a -> Row(Modifier.press(a.name) { Nav.artists(artists) }, verticalAlignment = Alignment.CenterVertically) { T(artists.joinToString(", ") { it.name }, 14, FontWeight.Bold) } }
        Spacer(Modifier.height(4.dp)); T(listOfNotNull(item.kind ?: "Album", p?.year?.ifEmpty { null }, if (songs.isEmpty()) null else length(songs)).joinToString(" • "), 13, c = Gray)
    }, icons = { if (songs.isNotEmpty()) ListIcons(songs, albumLink(id), title) }, note = when { failed -> { { Retry("Couldn't load this album.") { tries++ } } }; p == null -> { { Spinner() } }; songs.isEmpty() -> { { T("No kosher songs on this album.", 15, c = Gray, m = Modifier.padding(16.dp)) } }; else -> null })
}
@Composable fun ListIcons(songs: List<Track>, link: String?, title: String, like: Boolean = true) {
    if (like) { val all = songs.all { Library.isLiked(it.id) }; IconBtn(if (all) Icons.Rounded.CheckCircle else Icons.Rounded.AddCircleOutline, if (all) "Unlike all" else "Like all", if (all) Green else Gray, m = Modifier.offset(x = (-10).dp)) { Library.like(songs, !all) } }
    val down = songs.all { s -> Library.downloads.any { it.id == s.id } }; val here = down && songs.all { Audio.has(it.id) }
    Box(Modifier.offset(x = (-10).dp), Alignment.Center) { IconBtn(Icons.Rounded.DownloadForOffline, if (down) "Remove downloads" else "Download", if (here) Green else Gray) { if (down) Library.removeDownloads(songs) else Library.download(songs) }; if (down && !here) CircularProgressIndicator(Modifier.size(32.dp), Green, 2.dp) }
    IconBtn(Icons.AutoMirrored.Rounded.PlaylistAdd, "Add to playlist", Gray, m = Modifier.offset(x = (-10).dp)) { Menu.adding = songs }
    if (link != null) IconBtn(Icons.Rounded.Share, "Share", Gray, 21, m = Modifier.offset(x = (-10).dp)) { share(link, title) }
}
@Composable fun ArtistScreen(a: ArtistItem) {
    var page by remember { mutableStateOf(Engine.knownArtist(a.id)) }; var failed by remember { mutableStateOf(false) }; var tries by remember { mutableIntStateOf(0) }; var all by rememberSaveable { mutableStateOf(false) }; val rules = K.version
    LaunchedEffect(tries) { failed = false; try { val p = page ?: Engine.artist(a.id).also { page = it }; Engine.prepare(p.songs.filter(K::ok)); page = Engine.artistMore(a.id, p) } catch (e: java.io.IOException) { if (page == null) failed = true } }
    val p = page; val name = p?.name?.ifEmpty { null } ?: a.name; val thumb = p?.thumb?.ifEmpty { null } ?: a.thumb; val ok = K.ok(a.copy(name = name)); val c = tint(thumb); val list = rememberLazyListState(); val d = LocalDensity.current.density
    val up by remember { derivedStateOf { if (list.firstVisibleItemIndex > 0) 2000f else list.firstVisibleItemScrollOffset.toFloat() } }; val past by remember { derivedStateOf { up > 300 * d } }
    val songs = remember(p, rules) { if (ok) p?.songs.orEmpty().filter(K::ok) else emptyList() }; val albums = remember(p, rules) { if (ok) p?.albums.orEmpty().filter(K::ok) else emptyList() }; val videos = remember(p, rules) { if (ok) p?.videos.orEmpty().filter(K::ok) else emptyList() }
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxWidth().height(380.dp).graphicsLayer { translationY = -up.coerceAtMost(380 * d) * 0.5f }) { coil3.compose.AsyncImage(artUrl(thumb, 900), null, Modifier.fillMaxSize(), contentScale = androidx.compose.ui.layout.ContentScale.Crop); Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0f to Color(0x66000000), 0.3f to Color.Transparent, 1f to Base))) }
        LazyColumn(Modifier.fillMaxSize(), list, contentPadding = PaddingValues(bottom = BOTTOM)) {
            item { Box(Modifier.fillMaxWidth().height(330.dp).padding(16.dp), Alignment.BottomStart) { Column { T(name, 44, FontWeight.Black, lines = 2); p?.monthly?.ifEmpty { null }?.let { T(it, 13, c = Gray) } } } }
            item { Row(Modifier.fillMaxWidth().background(Base).padding(16.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) { val f = Library.follows(a.id)
                Box(Modifier.press { Library.toggleFollow(ArtistItem(a.id, name, thumb)) }.border(1.dp, if (f) Green else Gray, CircleShape).padding(16.dp, 7.dp)) { T(if (f) "Following" else "Follow", 13, FontWeight.Bold) }
                Spacer(Modifier.weight(1f)); if (songs.isNotEmpty()) { IconBtn(Icons.Rounded.Shuffle, "Shuffle", Gray, 26) { Hub.setShuffled(true); Hub.play(songs, songs.indices.random()) }; Spacer(Modifier.width(8.dp)); val mine = Hub.queue.firstOrNull()?.id == songs.first().id; PlayDot(mine && Hub.playing) { if (mine) Hub.toggle() else { Hub.setShuffled(false); Hub.play(songs) } } } } }
            if (failed) item { Retry("Couldn't load this artist.") { tries++ } } else if (p == null) item { Spinner() } else if (!ok) item { T("This artist isn't in Shir.", 15, c = Gray, m = Modifier.padding(16.dp)) }
            if (songs.isNotEmpty()) { item { T("Popular", 20, FontWeight.Bold, m = Modifier.background(Base).fillMaxWidth().padding(16.dp, 14.dp, 16.dp, 6.dp)) }
                itemsIndexed(if (all) songs else songs.take(5), { _, t -> t.id }) { i, t -> Row(Modifier.background(Base), verticalAlignment = Alignment.CenterVertically) { T("${i + 1}", 14, c = Gray, align = TextAlign.End, m = Modifier.width(34.dp)); Box(Modifier.weight(1f)) { SongRow(t, sub = t.plays?.let { "$it plays" } ?: t.artistLine) { Hub.setShuffled(false); Hub.play(songs, i) } } } }
                if (!all && songs.size > 5) item { Box(Modifier.fillMaxWidth().padding(8.dp), Alignment.Center) { Pill("See all ${songs.size} songs") { all = true } } } }
            fun shelf(t: String, l: List<AlbumItem>) { if (l.isNotEmpty()) item(key = t) { Box(Modifier.padding(top = 22.dp)) { Shelf(t) { items(l, { it.id }) { AlbumCard(it) } } } } }
            shelf("Albums", albums.filter { (it.kind ?: "Album") == "Album" }); shelf("Singles & EPs", albums.filter { (it.kind ?: "Album") != "Album" })
            if (videos.isNotEmpty()) item { Box(Modifier.padding(top = 22.dp)) { Shelf("Music videos (sound)") { items(videos, { it.id }) { SongCard(it) } } } }
            val like = p?.artists.orEmpty().filter { it.id != a.id && K.ok(it) }; if (like.isNotEmpty()) item { Box(Modifier.padding(top = 22.dp)) { Shelf("Fans also like") { items(like, { it.id }) { ArtistCard(it) } } } }
        }
        val bar by animateDpAsState(if (past) 0.dp else (-110).dp, spring(0.85f, 500f), label = "bar")
        Box(Modifier.offset(y = bar).fillMaxWidth().background(c).statusBarsPadding().height(54.dp), Alignment.Center) { T(name, 16, FontWeight.Bold, m = Modifier.padding(horizontal = 60.dp)) }
        BackButton()
    }
}
@Composable fun PlaylistScreen(id: String) { val p = Library.playlist(id); LaunchedEffect(p == null) { if (p == null) Nav.stack.removeAll { it == Route.ListPage(id) } }; if (p == null) return
    var naming by remember { mutableStateOf(false) }; var deleting by remember { mutableStateOf(false) }; K.version.let {}; val songs = p.tracks.filter(K::ok)
    SongsPage(p.name, songs, p.tracks.firstOrNull()?.art, cover = { PlaylistCover(p, 220.dp) }, playlist = id, meta = { p.about?.let { T(it, 13, c = Gray, lines = 3) }; T(length(songs), 13, c = Gray) },
        icons = { if (songs.isNotEmpty()) ListIcons(songs, null, p.name, false); IconBtn(Icons.Rounded.Edit, "Rename", Gray, 21, m = Modifier.offset(x = (-10).dp)) { naming = true }; IconBtn(Icons.Rounded.DeleteOutline, "Delete playlist", Gray, m = Modifier.offset(x = (-10).dp)) { deleting = true } },
        note = if (songs.isEmpty()) { { T("Nothing here yet. Add songs from their menu.", 15, c = Gray, m = Modifier.padding(16.dp)) } } else null)
    if (naming) NameDialog("Rename playlist", p.name, { naming = false }) { Library.rename(id, it) }
    if (deleting) AlertDialog({ deleting = false }, { TextButton({ deleting = false; Library.deletePlaylist(id) }) { T("Delete", 15, FontWeight.Bold, Color(0xFFFF6B6B)) } }, dismissButton = { TextButton({ deleting = false }) { T("Cancel", 15) } }, title = { T("Delete ${p.name}?", 20, FontWeight.Bold, lines = 2) }, text = { T("It's deleted from your account, on every device.", 15, c = Gray, lines = 3) }, containerColor = Card)
}
@Composable fun LikedScreen() { K.version.let {}; val l = Library.liked.filter(K::ok); SongsPage("Liked Songs", l, base = Color(0xFF4D33BF), cover = { LikedCover(220.dp) }, meta = { T(length(l), 13, c = Gray) }, icons = { if (l.isNotEmpty()) ListIcons(l, null, "", false) }, note = if (l.isEmpty()) { { T("Songs you like show here.", 15, c = Gray, m = Modifier.padding(16.dp)) } } else null) }
@Composable fun DownloadsScreen() { K.version.let {}; val l = Library.downloads.filter(K::ok); SongsPage("Downloaded", l, base = Color(0xFF0D6640), cover = { DownloadsCover(220.dp) }, meta = { T(length(l), 13, c = Gray); val n = l.count { !Audio.has(it.id) }; if (n > 0) T("$n not on this phone yet. They come over on Wi-Fi.", 13, c = Gray, lines = 2) }, icons = { if (l.any { !Audio.has(it.id) }) IconBtn(Icons.Rounded.DownloadForOffline, "Download all now", Gray, m = Modifier.offset(x = (-10).dp)) { Library.download(l) } }, note = if (l.isEmpty()) { { T("Songs you download play without internet.", 15, c = Gray, m = Modifier.padding(16.dp)) } } else null) }
@Composable fun ThemeScreen(title: String, q: String) { val (l, done) = themeSongs(title, q); SongsPage(title, l, l.firstOrNull()?.art, cover = { PlaylistCover(Playlist(name = title, tracks = l.take(4)), 220.dp) }, meta = { T(if (done) length(l) else "Loading…", 13, c = Gray) }, note = if (!done) { { Spinner() } } else null) }

// MARK: Search
class SearchModel(private val scope: CoroutineScope) {
    sealed interface Hit { val key: String; val text: String }
    data class S(val t: Track) : Hit { override val key = "s" + t.id; override val text = t.title + " " + t.artistLine }
    data class A(val a: AlbumItem) : Hit { override val key = "l" + a.id; override val text = a.title + " " + a.artistLine }
    data class R(val a: ArtistItem) : Hit { override val key = "a" + a.id; override val text = a.name }
    var words by mutableStateOf<List<String>>(emptyList()); private set
    var hits by mutableStateOf<List<Hit>>(emptyList()); private set
    var busy by mutableStateOf(false); private set
    var failed by mutableStateOf(false); private set
    var kind by mutableStateOf(0); private set          // 0 all, 1 songs, 2 artists, 3 albums
    private var q = ""; private var job: Job? = null; private val kept = HashMap<String, SearchResults>()

    fun type(raw: String) {
        val s = raw.trim(); if (s == q) return; q = s; kind = 0; failed = false; job?.cancel()
        if (s.isEmpty()) { words = emptyList(); hits = emptyList(); busy = false; return }
        val n = KosherWhitelist.normalize(s); val names = K.suggest(s); words = texts(names, emptyList())
        // At once: your own music, and what's on the screen that still fits.
        val mine = (Library.followed.map(::R) + (Library.recent + Library.liked + Library.downloads + Library.playlists.flatMap { it.tracks }).distinctBy { it.id }.filter(K::ok).map(::S)).filter { fits(it, n) }.take(4)
        val start = merge(mine + hits.filter { fits(it, n) }, of(Uploads.find(s))); if (start.isNotEmpty()) hits = start
        busy = true
        job = scope.launch {
            // The quick suggestions and the full search run side by side; each shows as soon as it's there.
            var whole = false
            launch { delay(60); val quick = get("suggest", s); if (quick != null) { words = texts(names, quick.texts); val l = ranked(of(quick), n); if (l.isNotEmpty()) hits = if (whole) merge(hits, l) else merge(start.filter { it in mine || it in l }, l) } }
            delay(170); full(s, n, mine); whole = true; busy = false
        }
    }
    private suspend fun full(s: String, n: String, mine: List<Hit>) = coroutineScope {
        val a = async { get("", s) }; val b = async { get("song", s) }; val r = listOfNotNull(a.await(), b.await()); failed = r.isEmpty()
        val l = ranked(r.flatMap(::of) + of(Uploads.find(s)), n); hits = merge(hits.filter { fits(it, n) }.ifEmpty { mine }, l)
        Engine.prepare(hits.filterIsInstance<S>().map { it.t })
    }
    fun pick(k: Int) { kind = k; val s = q; if (k == 0) return; scope.launch { get(listOf("", "song", "artist", "album")[k], s)?.let { if (s == q) hits = merge(hits, ranked(of(it), KosherWhitelist.normalize(s))) } } }
    private var seen = K.version
    /** Only when the rules really changed, not each time the page comes back. */
    fun rules(v: Int) { if (v != seen) { seen = v; recheck() } }
    private fun recheck() { hits = hits.filter(::ok); val s = q; q = ""; type(s) }
    private suspend fun get(k: String, s: String): SearchResults? = kept["$k|$s"] ?: try { (if (k == "suggest") Engine.call<SearchResults>("suggest", s) else Engine.search(s, k.ifEmpty { null })).also { if (kept.size > 200) kept.clear(); kept["$k|$s"] = it } } catch (_: java.io.IOException) { null }
    private fun ok(h: Hit) = when (h) { is S -> K.ok(h.t); is A -> K.ok(h.a); is R -> K.ok(h.a) }
    private fun of(r: SearchResults): List<Hit> = (r.artists.map(::R) + r.songs.map(::S) + r.albums.map(::A)).filter(::ok)
    /** Adds under what's there, so nothing jumps while you're reading. The same song twice shows once. */
    private fun merge(a: List<Hit>, b: List<Hit>): List<Hit> { val names = HashSet<String>(); return (a + b).distinctBy { it.key }.filter { it !is S || names.add(KosherWhitelist.normalize(it.text)) } }
    private fun fits(h: Hit, n: String): Boolean { val w = KosherWhitelist.normalize(h.text).split(" "); return n.isNotEmpty() && n.split(" ").all { x -> w.any { it.startsWith(x) } } }
    private fun ranked(l: List<Hit>, n: String) = l.sortedBy { h -> val m = fits(h, n); when (h) { is R -> { val x = KosherWhitelist.normalize(h.a.name); if (x == n) 0 else if (x.startsWith(n)) 1 else if (m) 2 else 5 }; is S -> if (m) 3 else 6; is A -> if (m) 4 else 7 } }
    private fun texts(names: List<String>, yt: List<String>) = (names.take(if (yt.isEmpty()) 5 else 3) + yt.filter { t -> val w = KosherWhitelist.normalize(t).split(" "); (2..minOf(4, w.size)).any { k -> w.windowed(k).any { K.filter.allowsName(it.joinToString(" ")) } } } + names).map { it.lowercase() }.distinct().take(5)
}
@Composable fun Search() {
    val scope = rememberCoroutineScope(); val m = remember { SearchModel(scope) }; var q by rememberSaveable { mutableStateOf("") }; val focus = remember { FocusRequester() }; val fm = LocalFocusManager.current; var active by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(q) { m.type(q); if (q.isNotEmpty()) K.freshen() }; LaunchedEffect(K.version) { m.rules(K.version) }
    val list = rememberLazyListState(); LaunchedEffect(Nav.again) { if (Nav.again > 0) { list.animateScrollToItem(0); if (active) focus.requestFocus() } }
    androidx.activity.compose.BackHandler(active || q.isNotEmpty()) { q = ""; active = false; fm.clearFocus() }
    fun opened(r: RecentItem) { Library.searched(r); fm.clearFocus() }
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        if (!active && q.isEmpty()) Row(Modifier.padding(16.dp, 10.dp, 16.dp, 0.dp), verticalAlignment = Alignment.CenterVertically) { Avatar(32.dp) { Nav.pick(Tab.SETTINGS) }; Spacer(Modifier.width(12.dp)); T("Search", 24, FontWeight.Bold) }
        Row(Modifier.padding(16.dp, 12.dp).fillMaxWidth().height(46.dp).clip(RoundedCornerShape(6.dp)).background(if (active) Card else Color.White).clickable { focus.requestFocus() }.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) { val c = if (active) Color.White else Color.Black
            Icon(Icons.Rounded.Search, null, tint = c); Spacer(Modifier.width(10.dp))
            BasicTextField(q, { q = it }, Modifier.weight(1f).focusRequester(focus).onFocusChanged { if (it.isFocused) active = true }, textStyle = TextStyle(c, 16.sp, FontWeight.Medium), singleLine = true, cursorBrush = SolidColor(Green), keyboardOptions = KeyboardOptions(KeyboardCapitalization.None, false, imeAction = ImeAction.Search), keyboardActions = KeyboardActions(onSearch = { if (q.trim().length > 1) Library.searched(RecentItem.query(q.trim())); fm.clearFocus() })) { f -> Box { if (q.isEmpty()) T("What do you want to listen to?", 16, c = if (active) Gray else Color(0xFF555555)); f() } }
            if (q.isNotEmpty()) IconBtn(Icons.Rounded.Close, "Clear", c, 20, 36) { q = "" } }
        if (q.isNotBlank()) Row(Modifier.padding(horizontal = 16.dp).padding(bottom = 8.dp), Arrangement.spacedBy(8.dp)) { listOf("All", "Songs", "Artists", "Albums").forEachIndexed { i, t -> Pill(t, m.kind == i) { m.pick(i) } } }
        LazyColumn(Modifier.fillMaxSize().imePadding(), list, contentPadding = PaddingValues(bottom = BOTTOM)) {
            if (q.isBlank() && !active) { item { T("Browse all", 18, FontWeight.Bold, m = Modifier.padding(16.dp, 4.dp, 16.dp, 12.dp)) }
                val colors = listOf(0xFFDB2687, 0xFF1F7354, 0xFF1F3366, 0xFF751CDB, 0xFFDB3333, 0xFF787878, 0xFFE6731A)
                item { Column(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(14.dp)) { HomeFeed.themes.withIndex().chunked(2).forEach { r -> Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) { r.forEach { (i, t) -> Box(Modifier.weight(1f).height(98.dp).press(t.first) { Nav.open(Route.Theme(t.first, t.second)) }.clip(RoundedCornerShape(8.dp)).background(Color(colors[i]))) { T(t.first, 16, FontWeight.Bold, lines = 2, m = Modifier.padding(12.dp).fillMaxWidth(0.75f)); K.home?.mixes?.firstOrNull { it.title == t.first }?.songs?.firstOrNull()?.let { s -> Box(Modifier.align(Alignment.BottomEnd).offset(14.dp, 8.dp).graphicsLayer { rotationZ = 25f }) { Art(s.track().art, 64.dp) } } } }; if (r.size == 1) Spacer(Modifier.weight(1f)) } } } }
                return@LazyColumn }
            if (q.isBlank()) { val l = Library.searches.filter { it.track?.let(K::ok) ?: true }
                if (l.isNotEmpty()) item { T("Recent searches", 17, FontWeight.Bold, m = Modifier.padding(16.dp, 4.dp, 16.dp, 8.dp)) }
                items(l, { it.id }) { r -> Row(Modifier.fillMaxWidth().animateItem().press(r.title) { when (r.kind) { "artist" -> Nav.open(Route.Artist(ArtistItem(r.id, r.title, r.thumb))); "album" -> Nav.album(AlbumItem(r.id, r.title, thumb = r.thumb)); "song" -> r.track?.let { Hub.play(listOf(it)) }; else -> q = r.title } }.padding(16.dp, 6.dp, 4.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) { if (r.kind == "query") Box(Modifier.size(50.dp), Alignment.Center) { Icon(Icons.Rounded.History, null, tint = Gray) } else Art(r.thumb, 50.dp, r.kind == "artist"); Spacer(Modifier.width(12.dp)); Column(Modifier.weight(1f)) { T(r.title, 16); if (r.subtitle.isNotEmpty()) T(r.subtitle, 13, c = Gray) }; IconBtn(Icons.Rounded.Close, "Remove", Gray, 18) { Library.forget(r) } } }
                if (l.isNotEmpty()) item { Box(Modifier.padding(16.dp)) { Pill("Clear recent searches") { Library.forget(null) } } }
                return@LazyColumn }
            if (m.kind == 0) items(if (m.hits.isEmpty()) m.words else m.words.take(2), { "w$it" }) { w -> Row(Modifier.fillMaxWidth().press(w) { q = w; fm.clearFocus() }.padding(16.dp, 9.dp), verticalAlignment = Alignment.CenterVertically) { Icon(Icons.Rounded.Search, null, Modifier.size(20.dp), Gray); Spacer(Modifier.width(16.dp)); T(w, 16) } }
            val shown = m.hits.filter { m.kind == 0 || m.kind == 1 && it is SearchModel.S || m.kind == 2 && it is SearchModel.R || m.kind == 3 && it is SearchModel.A }
            items(shown, { it.key }) { h -> Box(Modifier.animateItem()) { when (h) {
                is SearchModel.S -> SongRow(h.t, sub = "Song • " + h.t.artistLine) { opened(RecentItem.song(h.t)); Hub.setShuffled(false); Hub.play(listOf(h.t)) }
                is SearchModel.R -> HitRow(h.a.name, "Artist", h.a.thumb, true) { opened(RecentItem.artist(h.a)); Nav.open(Route.Artist(h.a)) }
                is SearchModel.A -> HitRow(h.a.title, (h.a.kind ?: "Album") + " • " + h.a.artistLine, h.a.thumb, false) { opened(RecentItem.album(h.a)); Nav.album(h.a) } } } }
            if (m.busy && shown.isEmpty()) item { Spinner() } else if (!m.busy && shown.isEmpty()) item { T(if (m.failed) "Couldn't search. Check your internet." else "Nothing kosher found for “$q”.", 15, c = Gray, lines = 2, m = Modifier.padding(16.dp)) }
        }
    }
}
@Composable private fun HitRow(title: String, sub: String, art: String, round: Boolean, f: () -> Unit) = Row(Modifier.fillMaxWidth().press(title, f = f).padding(16.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) { Art(art, 50.dp, round); Spacer(Modifier.width(12.dp)); Column(Modifier.weight(1f)) { T(title, 16); T(sub, 13, c = Gray) }; Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = Gray) }

// MARK: Your Library
@Composable fun LibraryScreen() {
    var filter by rememberSaveable { mutableStateOf<Int?>(null) }; var naming by remember { mutableStateOf(false) }; var grid by rememberSaveable { mutableStateOf(Prefs.on("libraryGrid", true)) }; var abc by rememberSaveable { mutableStateOf(false) }
    class E(val key: String, val title: String, val sub: String, val art: @Composable (Dp) -> Unit, val f: () -> Unit)
    val all = buildList {
        if (filter == null || filter == 0) add(E("liked", "Liked Songs", "Playlist • ${Library.liked.size} songs", { LikedCover(it) }) { Nav.open(Route.Liked) })
        if (filter == null || filter == 2) add(E("downloads", "Downloaded", "${Library.downloads.size} songs", { DownloadsCover(it) }) { Nav.open(Route.Downloads) })
        val rest = buildList { if (filter == null || filter == 0) Library.playlists.forEach { p -> add(E(p.id, p.name, "Playlist • ${p.tracks.size} songs", { PlaylistCover(p, it) }) { Nav.open(Route.ListPage(p.id)) }) }
            if (filter == 2) Library.playlists.filter { p -> p.tracks.isNotEmpty() && p.tracks.all { Library.isDownloaded(it.id) } }.forEach { p -> add(E(p.id, p.name, "Playlist • ${p.tracks.size} songs", { PlaylistCover(p, it) }) { Nav.open(Route.ListPage(p.id)) }) }
            if (filter == null || filter == 2) Library.downloads.filter { it.album?.id?.startsWith("MPRE") == true && K.ok(it) }.groupBy { it.album!!.id }.filter { it.value.size > 1 }.forEach { (id, l) -> val t = l.first(); add(E(id, t.album!!.name, "Album • ${t.artistLine}", { Art(t.art, it) }) { Nav.album(AlbumItem(id, t.album.name, t.artists, null, t.thumb)) }) }
            if (filter == null || filter == 1) Library.followed.filter(K::ok).forEach { a -> add(E(a.id, a.name, "Artist", { Art(a.thumb, it, true) }) { Nav.open(Route.Artist(a)) }) } }
        addAll(if (abc) rest.sortedBy { it.title.lowercase() } else rest) }
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        Row(Modifier.padding(16.dp, 10.dp, 6.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) { Avatar(32.dp) { Nav.pick(Tab.SETTINGS) }; Spacer(Modifier.width(12.dp)); T("Your Library", 24, FontWeight.Bold, m = Modifier.weight(1f)); IconBtn(Icons.Rounded.Add, "New playlist", size = 28) { naming = true } }
        Row(Modifier.padding(16.dp, 4.dp), Arrangement.spacedBy(8.dp)) { listOf("Playlists", "Artists", "Downloaded").forEachIndexed { i, t -> AnimatedVisibility(filter == null || filter == i) { Pill(t, filter == i) { filter = if (filter == i) null else i } } } }
        Row(Modifier.fillMaxWidth().padding(16.dp, 4.dp, 6.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) { Row(Modifier.press { abc = !abc }, verticalAlignment = Alignment.CenterVertically) { Icon(Icons.Rounded.SwapVert, null, Modifier.size(18.dp), Color.White); Spacer(Modifier.width(6.dp)); T(if (abc) "Alphabetical" else "Recents", 13, FontWeight.Medium) }; Spacer(Modifier.weight(1f)); IconBtn(if (grid) Icons.AutoMirrored.Rounded.List else Icons.Rounded.GridView, if (grid) "Show as a list" else "Show as a grid", size = 20) { grid = !grid; Prefs.on("libraryGrid", true, grid) } }
        LazyVerticalGrid(if (grid) GridCells.Adaptive(104.dp) else GridCells.Fixed(1), contentPadding = PaddingValues(16.dp, 4.dp, 16.dp, BOTTOM), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(if (grid) 18.dp else 12.dp)) {
            items(all, { it.key }) { e -> if (grid) BoxWithConstraints(Modifier.animateItem()) { val w = maxWidth; Column(Modifier.press(e.title, f = e.f)) { e.art(w); Spacer(Modifier.height(6.dp)); T(e.title, 13, FontWeight.Medium); T(e.sub, 12, c = Gray) } }
                else Row(Modifier.animateItem().fillMaxWidth().press(e.title, f = e.f), verticalAlignment = Alignment.CenterVertically) { e.art(64.dp); Spacer(Modifier.width(12.dp)); Column { T(e.title, 16); T(e.sub, 13, c = Gray) } } } }
    }
    if (naming) NameDialog("New playlist", "", { naming = false }) { val p = Library.newPlaylist(it); Nav.open(Route.ListPage(p.id)) }
}
