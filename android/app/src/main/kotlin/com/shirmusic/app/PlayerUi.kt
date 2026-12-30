package com.shirmusic.app

import android.app.Activity as AndroidActivity
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.input.nestedscroll.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*

/** False in the big player while it waits below the screen: nothing in it moves then, so it costs no battery. */
val LocalShown = staticCompositionLocalOf { true }
/** The big player. It follows the finger all the way, and the page behind and the bars move with it. */
object Sheet {
    /** 0 = away, 1 = all the way up. Set at once while dragging, so nothing is left half done behind the finger. */
    var at by mutableFloatStateOf(0f); private set
    var open by mutableStateOf(false); private set
    var scope: CoroutineScope? = null
    private var move: Job? = null
    /** Always moves there, also when it already counts as open: a tap can never do nothing. */
    fun go(up: Boolean, speed: Float = 0f) {
        say { "go $up speed $speed from $at" }
        open = up; move?.cancel(); val s = scope
        if (s == null) { at = if (up) 1f else 0f; return }
        move = s.launch { animate(at, if (up) 1f else 0f, speed.coerceIn(-8f, 8f), spring(0.9f, 380f, 0.0005f)) { v, _ -> at = v.coerceIn(0f, 1f) }; at = if (up) 1f else 0f }
    }
    private inline fun say(f: () -> String) { if (BuildConfig.LAB) Log.add("sheet: " + f()) }
    fun drag(part: Float) { move?.cancel(); at = (at + part).coerceIn(0f, 1f); say { "drag $part -> $at" } }
    // Where the finger was on the screen, and when, by the screen's own clock.
    private val trail = ArrayDeque<Pair<Long, Float>>()
    fun finger(t: Long, y: Float, down: Boolean) { if (down) trail.clear(); trail += t to y; while (trail.size > 2 && t - trail.first().first > 100) trail.removeFirst() }
    /**
     * The finger is off. A flick decides, else a quarter of the way is enough. How fast it was comes from [finger]: however late
     * the app got to hear it, a quick swipe stays a quick swipe. (Compose's own figure called one standing still, or backwards.)
     */
    fun let(height: Float) {
        val a = trail.firstOrNull(); val b = trail.lastOrNull()
        val speed = if (a == null || b == null || b.first <= a.first) 0f else (a.second - b.second) / height * 1000 / (b.first - a.first)
        go(if (kotlin.math.abs(speed) > 0.15f) speed > 0 else at > if (open) 0.75f else 0.25f, speed)
    }
    fun close() { if (open || at > 0f) go(false) }
}
/** On the whole screen, which never moves: tells [Sheet] where the finger is, without taking anything from what's under it. */
fun Modifier.watchesFinger() = pointerInput(Unit) { awaitPointerEventScope { while (true) { val e = awaitPointerEvent(androidx.compose.ui.input.pointer.PointerEventPass.Initial); val c = e.changes.firstOrNull() ?: continue
    val first = c.pressed && !c.previousPressed; if (!first) c.historical.forEach { Sheet.finger(it.uptimeMillis, it.position.y, false) }; Sheet.finger(c.uptimeMillis, c.position.y, first) } } }
/** Pulls the player up. */
fun Modifier.pullsUp(height: () -> Float) = pointerInput(Unit) {
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false); var y = down.position.y
        fun move(c: androidx.compose.ui.input.pointer.PointerInputChange) { Sheet.drag((y - c.position.y) / height()); y = c.position.y }
        val first = awaitVerticalTouchSlopOrCancellation(down.id) { c, _ -> c.consume() } ?: return@awaitEachGesture; move(first)
        while (true) { val c = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break; move(c); c.consume(); if (!c.pressed) break }
        Sheet.let(height())
    }
}
@Composable fun position(): Double {
    var t by remember { mutableDoubleStateOf(Hub.time) }
    val shown = LocalShown.current
    LaunchedEffect(Hub.current?.id, Hub.playing, shown) { if (!shown) return@LaunchedEffect; while (true) { t = Hub.time; delay(if (!Hub.playing) 500 else 200) } }
    return t
}
@Composable fun Mini(m: Modifier = Modifier, open: () -> Unit) {
    val away = Connect.remote; val t = away?.state?.current ?: Hub.current ?: return; val c = tint(t.art)
    Column(m.padding(horizontal = 8.dp).clip(RoundedCornerShape(8.dp)).background(c).clickable(onClickLabel = "Open the player") { if (away != null) Menu.devices = true else open() }) {
        Row(Modifier.padding(8.dp, 8.dp, 4.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Art(t.art, 40.dp); Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) { T(t.title, 14, FontWeight.SemiBold)
                if (away != null) Row(verticalAlignment = Alignment.CenterVertically) { Icon(Icons.Rounded.Devices, null, Modifier.size(13.dp), Green); Spacer(Modifier.width(4.dp)); T("Playing on ${away.name}", 12, c = Green) }
                else T(Hub.error ?: if (Hub.loading) "Loading…" else t.artistLine, 12, c = Color(0xB3FFFFFF)) }
            Like(t)
            val on = away?.state?.isPlaying ?: Hub.playing
            IconBtn(if (on) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (on) "Pause" else "Play", size = 30) { if (away != null) Connect.send("pause", away.id) else Hub.toggle() }
        }
        if (away == null) { val p = position(); Box(Modifier.padding(horizontal = 8.dp).fillMaxWidth().height(2.dp).background(Color(0x40FFFFFF), CircleShape)) { Box(Modifier.fillMaxHeight().fillMaxWidth(if (Hub.duration > 0) (p / Hub.duration).toFloat().coerceIn(0f, 1f) else 0f).background(Color.White, CircleShape)) }; Spacer(Modifier.height(2.dp)) }
    }
}
@Composable fun Like(t: Track, size: Int = 24) { val on = Library.isLiked(t.id); val s = remember { Animatable(1f) }; LaunchedEffect(on) { if (on) { s.snapTo(0.8f); s.animateTo(1f, spring(0.4f, 500f)) } }; val h = LocalHapticFeedback.current
    IconBtn(if (on) Icons.Rounded.CheckCircle else Icons.Rounded.AddCircleOutline, if (on) "Remove from Liked Songs" else "Add to Liked Songs", if (on) Green else Color.White, size, m = Modifier.graphicsLayer { scaleX = s.value; scaleY = s.value }) { h.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress); Library.toggleLike(t) } }

/** Lyrics of the song that's playing, from the same sources as on the iPhone. */
object Lyrics {
    var id by mutableStateOf(""); private set
    var results by mutableStateOf<List<LyricsResult>>(emptyList()); private set
    var pick by mutableIntStateOf(0)
    var loading by mutableStateOf(false); private set
    private val kept = LinkedHashMap<String, List<LyricsResult>>(); private var job: Job? = null
    val current get() = results.getOrNull(pick)
    fun load(t: Track) { if (id == t.id && (loading || results.isNotEmpty())) return; id = t.id; pick = 0; job?.cancel(); results = kept[t.id].orEmpty(); if (results.isNotEmpty()) return; loading = true
        job = main.launch { try { val r = Engine.lyrics(t); if (id == t.id) { results = r; if (r.isNotEmpty()) { if (kept.size > 40) kept.remove(kept.keys.first()); kept[t.id] = r } } } catch (_: java.io.IOException) {} finally { if (id == t.id) loading = false } } }
}

@Composable fun PlayerSheet(height: Float) {
    val t = Hub.current ?: return; val c = tint(t.art); var page by remember { mutableStateOf("") }; val scroll = rememberScrollState()
    val seen by remember { derivedStateOf { Sheet.at > 0f } }; LaunchedEffect(t.id, seen) { if (seen) Lyrics.load(t) }
    BackHandler(Sheet.open) { if (page.isNotEmpty()) page = "" else if (scroll.value > 0) main.launch { withContext(AndroidUiDispatcher.Main) { scroll.animateScrollTo(0) } } else Sheet.close() }
    // Pulling down closes it only from the top of the page.
    val nested = remember(height) { object : NestedScrollConnection {
        private var touching = false; private var fromTop = false
        override fun onPreScroll(a: Offset, s: NestedScrollSource): Offset { if (s == NestedScrollSource.UserInput && !touching) { touching = true; fromTop = scroll.value == 0 }
            return if (Sheet.at < 1f && a.y < 0) { Sheet.drag(-a.y / height); a } else Offset.Zero }
        override fun onPostScroll(used: Offset, a: Offset, s: NestedScrollSource): Offset = if (fromTop && a.y > 0 && s == NestedScrollSource.UserInput) { Sheet.drag(-a.y / height); a } else Offset.Zero
        override suspend fun onPreFling(v: Velocity): Velocity { touching = false; return if (Sheet.at < 1f) { Sheet.let(height); v } else Velocity.Zero }
    } }
    Box(Modifier.fillMaxSize().clip(RoundedCornerShape(topStart = 14.dp * (1 - Sheet.at), topEnd = 14.dp * (1 - Sheet.at))).background(Base).background(Brush.verticalGradient(listOf(c, androidx.compose.ui.graphics.lerp(c, Base, 0.75f), Base)))) {
        BoxWithConstraints(Modifier.fillMaxSize().statusBarsPadding()) {
            val full = maxHeight; val wide = maxWidth > maxHeight; val art = if (wide) min(maxHeight - 120.dp, maxWidth * 0.4f) else min(maxWidth - 48.dp, maxHeight * 0.46f)
            Column(Modifier.fillMaxSize().nestedScroll(nested).verticalScroll(scroll).padding(horizontal = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Column(Modifier.widthIn(max = if (wide) 1000.dp else 560.dp).fillMaxWidth().height(full - 24.dp).navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
                    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        IconBtn(Icons.Rounded.KeyboardArrowDown, "Close", size = 32, m = Modifier.offset(x = (-8).dp)) { Sheet.close() }
                        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) { T("PLAYING FROM ARTIST", 10, FontWeight.SemiBold, Color(0xCCFFFFFF)); T(t.artists.firstOrNull()?.name ?: "", 14, FontWeight.Bold, m = Modifier.press { Nav.artists(t.artists) }) }
                        IconBtn(Icons.Rounded.MoreVert, "More", m = Modifier.offset(x = 10.dp)) { Menu.open(t) }
                    }
                    if (wide) Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) { Cover(t, art); Spacer(Modifier.width(32.dp)); Column(Modifier.weight(1f)) { Controls(t) { page = it } } }
                    else { Spacer(Modifier.weight(1f)); Cover(t, art); Spacer(Modifier.weight(1f)); Controls(t) { page = it }; Spacer(Modifier.weight(0.35f)) }
                }
                LyricsCard { page = "lyrics" }
                Hub.queue.getOrNull(Hub.index + 1)?.takeIf { !Hub.shuffle }?.let { n -> Spacer(Modifier.height(14.dp)); Column(Modifier.widthIn(max = 560.dp).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Card).padding(16.dp)) { Row { T("Up next", 16, FontWeight.Bold, m = Modifier.weight(1f)); T("Open queue", 14, FontWeight.SemiBold, Green, m = Modifier.press { page = "queue" }) }; Spacer(Modifier.height(12.dp)); Row(Modifier.fillMaxWidth().press("Play next song") { Hub.next() }, verticalAlignment = Alignment.CenterVertically) { Art(n.art, 52.dp); Spacer(Modifier.width(12.dp)); Column { T(n.title, 16); T(n.artistLine, 13, c = Gray) } } } }
                Spacer(Modifier.height(24.dp).navigationBarsPadding())
            }
            // Past the controls, the song's name and play button stay at the top.
            val past by remember { derivedStateOf { scroll.value > scroll.viewportSize * 0.8f && scroll.viewportSize > 0 } }
            AnimatedVisibility(past, enter = slideInVertically { -it * 2 }, exit = slideOutVertically { -it * 2 }) { Row(Modifier.fillMaxWidth().background(c).padding(20.dp, 6.dp, 10.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) { Column(Modifier.weight(1f)) { T(t.title, 15, FontWeight.SemiBold); T(t.artistLine, 12, c = Color(0xB3FFFFFF)) }; Like(t); IconBtn(if (Hub.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (Hub.playing) "Pause" else "Play", size = 28) { Hub.toggle() } } }
        }
        AnimatedVisibility(page == "lyrics", enter = slideInVertically(spring(0.9f, 400f)) { it }, exit = slideOutVertically(spring(1f, 500f)) { it }) { LyricsPage(t, c) { page = "" } }
        AnimatedVisibility(page == "queue", enter = slideInVertically(spring(0.9f, 400f)) { it }, exit = slideOutVertically(spring(1f, 500f)) { it }) { QueuePage { page = "" } }
    }
}
@Composable private fun Cover(t: Track, size: Dp) = AnimatedContent(t, transitionSpec = { (slideInHorizontally(spring(0.9f, 350f)) { it } togetherWith slideOutHorizontally(spring(1f, 400f)) { -it }).using(SizeTransform(false)) }, contentKey = { it.id }, label = "cover") { x -> Box(Modifier.padding(4.dp).shadow(18.dp, RoundedCornerShape(8.dp))) { Art(x.art, size, corner = 8) } }
@Composable private fun Controls(t: Track, page: (String) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) { Column(Modifier.weight(1f)) { T(t.title, 22, FontWeight.Bold, m = Modifier.basicMarquee()); T(Hub.error ?: t.artistLine, 16, c = Color(0xB3FFFFFF), m = Modifier.press { Nav.artists(t.artists) }) }; Like(t, 30) }
    Spacer(Modifier.height(10.dp)); SeekBar(); Spacer(Modifier.height(4.dp))
    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        IconBtn(Icons.Rounded.Shuffle, if (Hub.shuffle) "Shuffle is on" else "Shuffle", if (Hub.shuffle) Green else Color.White, 26, m = Modifier.offset(x = (-8).dp)) { Hub.setShuffled(!Hub.shuffle) }
        IconBtn(Icons.Rounded.SkipPrevious, "Previous", size = 42, box = 54) { Hub.previous() }
        Box(Modifier.size(66.dp).press(if (Hub.playing) "Pause" else "Play") { Hub.toggle() }.background(Color.White, CircleShape), Alignment.Center) { if (Hub.loading) CircularProgressIndicator(Modifier.size(28.dp), Color.Black, 3.dp) else Icon(if (Hub.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (Hub.playing) "Pause" else "Play", Modifier.size(38.dp), Color.Black) }
        IconBtn(Icons.Rounded.SkipNext, "Next", size = 42, box = 54) { Hub.next() }
        IconBtn(if (Hub.repeat == 2) Icons.Rounded.RepeatOne else Icons.Rounded.Repeat, listOf("Repeat", "Repeating everything", "Repeating this song")[Hub.repeat], if (Hub.repeat > 0) Green else Color.White, 26, m = Modifier.offset(x = 8.dp)) { Hub.setAgain((Hub.repeat + 1) % 3) }
    }
    Spacer(Modifier.height(10.dp))
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) { IconBtn(Icons.Rounded.Devices, "Devices", size = 21, m = Modifier.offset(x = (-10).dp)) { Menu.devices = true }; Spacer(Modifier.weight(1f)); IconBtn(Icons.Rounded.Lyrics, "Lyrics", size = 21) { page("lyrics") }; IconBtn(Icons.Rounded.Share, "Share", size = 21) { share(songLink(t.id), t.title) }; IconBtn(Icons.AutoMirrored.Rounded.QueueMusic, "Queue", size = 23, m = Modifier.offset(x = 10.dp)) { page("queue") } }
}
@Composable private fun SeekBar() {
    val now = position(); var held by remember { mutableStateOf<Float?>(null) }; var w by remember { mutableIntStateOf(1) }; val d = Hub.duration; val f = held ?: if (d > 0) (now / d).toFloat().coerceIn(0f, 1f) else 0f; val thick by animateDpAsState(if (held != null) 8.dp else 4.dp, label = "bar")
    Box(Modifier.fillMaxWidth().height(28.dp).onSizeChanged { w = it.width.coerceAtLeast(1) }.semantics { contentDescription = "Position"; progressBarRangeInfo = ProgressBarRangeInfo(f, 0f..1f); setProgress { Hub.seek(it * d); true } }
        .pointerInput(d) { awaitEachGesture { val a = awaitFirstDown(); a.consume(); held = (a.position.x / w).coerceIn(0f, 1f); while (true) { val e = awaitPointerEvent().changes.firstOrNull { it.id == a.id } ?: break; e.consume(); held = (e.position.x / w).coerceIn(0f, 1f); if (!e.pressed) break }; held?.let { Hub.seek(it * d) }; held = null } }, Alignment.CenterStart) {
        Box(Modifier.fillMaxWidth().height(thick).background(Color(0x4DFFFFFF), CircleShape)); Box(Modifier.fillMaxWidth(f).height(thick).background(Color.White, CircleShape)); Box(Modifier.offset { IntOffset((w * f).toInt() - 6.dp.roundToPx(), 0) }.size(12.dp).background(Color.White, CircleShape)) }
    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) { T(clock((f * d).toInt()), 12, c = Color(0xB3FFFFFF)); T("-" + clock((d - f * d).toInt()), 12, c = Color(0xB3FFFFFF)) }
}
@Composable private fun LyricsCard(open: () -> Unit) { val r = Lyrics.current; val c = tint(Hub.current?.art)
    Column(Modifier.widthIn(max = 560.dp).fillMaxWidth().press("Open lyrics", f = open).clip(RoundedCornerShape(12.dp)).background(androidx.compose.ui.graphics.lerp(c, Color.White, 0.12f)).padding(16.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) { T("Lyrics", 16, FontWeight.Bold); if (r != null) T("  · ${r.source}", 13, FontWeight.SemiBold, Color(0xB3FFFFFF)); Spacer(Modifier.weight(1f)); Icon(Icons.Rounded.OpenInFull, null, Modifier.size(18.dp), Color.White) }
        Spacer(Modifier.height(12.dp))
        val lines = remember(r) { r?.synced?.let(Lrc::parse).orEmpty() }
        if (lines.isNotEmpty()) { val now = position(); val i = lines.indexOfLast { it.t <= now + 0.15 }.coerceAtLeast(0); val lo = (i - 1).coerceIn(0, (lines.size - 7).coerceAtLeast(0)); Column(Modifier.animateContentSize(), Arrangement.spacedBy(8.dp)) { for (k in lo until minOf(lines.size, lo + 7)) Line(lines[k].text, 20, if (k <= i) Color.White else Color(0x99000000)) } }
        else if (r?.plain != null) r.plain.split("\n").take(7).forEach { Line(it, 18, Color.White) }
        else if (Lyrics.loading) Spinner() else T("No lyrics for this song.", 14, c = Color(0xCCFFFFFF)) } }
@Composable private fun Line(s: String, size: Int, c: Color, m: Modifier = Modifier) = Text(s.ifEmpty { "♪" }, m.fillMaxWidth(), c, fontSize = size.sp, fontWeight = FontWeight.Bold, lineHeight = (size * 1.3f).sp, style = LocalTextStyle.current.copy(textDirection = TextDirection.Content), textAlign = TextAlign.Start)
@Composable private fun LyricsPage(t: Track, c: Color, close: () -> Unit) { val view = LocalView.current
    DisposableEffect(Unit) { val w = (view.context as? AndroidActivity)?.window; w?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); onDispose { w?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) } }
    val r = Lyrics.current; val lines = remember(r) { r?.synced?.let(Lrc::parse).orEmpty() }; val list = rememberLazyListState(); var choosing by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().background(androidx.compose.ui.graphics.lerp(c, Color.White, 0.08f)).clickable(remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, null) {}.statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.padding(12.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) { IconBtn(Icons.Rounded.KeyboardArrowDown, "Close lyrics", size = 32, f = close); Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) { T(t.title, 15, FontWeight.Bold); T(t.artistLine, 13, c = Color(0xCCFFFFFF)) }
            Box { IconBtn(Icons.Rounded.MoreVert, "Lyrics source") { choosing = true }; DropdownMenu(choosing, { choosing = false }, containerColor = Card) { Lyrics.results.forEachIndexed { i, x -> DropdownMenuItem({ T(x.source + if (x.synced != null) " (synced)" else "", 15, c = if (i == Lyrics.pick) Green else Color.White) }, { Lyrics.pick = i; choosing = false }) }; if (Lyrics.results.isEmpty()) DropdownMenuItem({ T("No other lyrics", 15) }, { choosing = false }) } } }
        if (lines.isNotEmpty()) { val now = position(); val i = lines.indexOfLast { it.t <= now + 0.15 }; val touched by list.interactionSource.collectIsDraggedAsState(); var away by remember { mutableStateOf(false) }
            LaunchedEffect(touched) { if (touched) away = true else if (away) { delay(3000); away = false } }
            LaunchedEffect(i, away) { if (!away && i >= 0) list.animateScrollToItem(i, -(list.layoutInfo.viewportSize.height * 0.33f).toInt()) }
            LazyColumn(Modifier.weight(1f), list, contentPadding = PaddingValues(24.dp, 20.dp, 24.dp, 300.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) { itemsIndexed(lines) { k, l -> val col by animateColorAsState(if (k <= i) Color.White else Color(0x8C000000), label = "line"); Line(l.text, 26, col, Modifier.press { Hub.seek(l.t) }) } } }
        else LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(24.dp)) { if (r?.plain != null) items(r.plain.split("\n")) { Line(it, 22, Color.White, Modifier.padding(vertical = 4.dp)) } else item { if (Lyrics.loading) Spinner() else T("No lyrics for this song.", 18, FontWeight.Bold) } }
        Row(Modifier.fillMaxWidth().padding(24.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) { T(r?.source ?: "", 13, c = Color(0xCCFFFFFF), m = Modifier.weight(1f)); PlayDot(Hub.playing, 54, Color.White) { Hub.toggle() } }
    } }
@Composable private fun QueuePage(close: () -> Unit) = Column(Modifier.fillMaxSize().background(Base).clickable(remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, null) {}.statusBarsPadding()) {
    Row(Modifier.padding(16.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) { T("Queue", 20, FontWeight.Bold, m = Modifier.weight(1f)); if (Hub.queue.size > Hub.index + 1) { T("Clear", 14, FontWeight.SemiBold, Gray, m = Modifier.press { Hub.clearQueue() }.padding(10.dp)) }; T("Done", 14, FontWeight.Bold, m = Modifier.press(f = close).padding(10.dp)) }
    val list = rememberLazyListState(Hub.index)
    LazyColumn(Modifier.fillMaxSize(), list, contentPadding = PaddingValues(bottom = 60.dp)) { itemsIndexed(Hub.queue, { i, t -> t.id + "|" + Hub.queue.subList(0, i).count { it.id == t.id } }) { i, t -> Row(Modifier.animateItem().fillMaxWidth().press("Play") { Hub.jump(i) }.padding(16.dp, 6.dp, 4.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) { Art(t.art, 48.dp); Spacer(Modifier.width(12.dp)); Column(Modifier.weight(1f)) { T(t.title, 15, FontWeight.SemiBold, if (i == Hub.index) Green else Color.White); T(t.artistLine, 13, c = Gray) }; if (i != Hub.index) IconBtn(Icons.Rounded.Close, "Remove from the queue", Gray, 18) { Hub.remove(i) } } } }
}
